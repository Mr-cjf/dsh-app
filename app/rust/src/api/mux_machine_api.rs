//! `mux_kernel` 的同步 FFI 桥（一个 `MuxMachineBridge` 对应一个 `DshMux`）。
//!
//! 桥只做三件事：把 Dart 输入逐字段转成内核输入、把内核 turn 逐字段转成 Dart、
//! 把内核的拒绝/动作序列一个不落地交回去。桥自己不执行 I/O、不 await、不取
//! 时钟/随机数、不持第二份状态：所有 `ApiMux*` DTO 都是每次调用从内核现读现转。
//!
//! 内核（`crate::mux_kernel`）保持 crate private，不 `pub use` 任何 `Core*`
//! 类型；这里的 DTO 是唯一的跨桥形状。
//!
//! # 壳层合同（Dart 侧必须遵守）
//!
//! - 严格按 `actions` 顺序同步执行，不得合并、重排、延后。
//! - 带票动作（`OpenLink` / `StartLink` / `OpenEvents` / `CloseLink` /
//!   `OpenStream` / `SendItem` / `EndUplink` / `CancelStream` 八种网络动作，以及
//!   `PublishGeneration` / `PublishHostEvent` 两个本地投影）执行前必须先发
//!   `ClaimAction { ticket }`：
//!   - `claim == null`：不是 claim turn；
//!   - `claim == false`：跳过该动作，**不得回任何 outcome**；
//!   - `claim == true`：立即执行，且到实际 carrier 调用之间不得插入 await、
//!     tracer 或用户回调；之后按种类回 `IoOutcome`（网络）或 `ActionDone`
//!     （投影），一次 settle。
//! - 网络动作的票据号就是它的 `effect`，不另配号（内核共用同一 u64 空间）。
//! - `ReleaseObjects` 没有票，任何路径都不得筛掉、比较或提前释放。
//! - `CloseRequested` 是状态机输入（normal close），不是 `dispose`；`dispose`
//!   是桥的生命周期终结，幂等，之后 `step` 稳定返回
//!   [`ApiMuxBridgeError::Disposed`]。
//! - FFI 调用抛错时壳层执行独立的紧急永久关闭，不回退到 Dart 状态机。

use crate::mux_kernel::{
    CoreMuxAction, CoreMuxConfig, CoreMuxConnectionState, CoreMuxError, CoreMuxErrorKind,
    CoreMuxFrame, CoreMuxGenerationInfo, CoreMuxHostEvent, CoreMuxHostEventKind, CoreMuxInput,
    CoreMuxIoStatus, CoreMuxKernel, CoreMuxPayload, CoreMuxReadyInfo, CoreMuxRejection,
    CoreMuxTimerPurpose, CoreMuxTurn,
};

// ---------------------------------------------------------------------------
// 桥错误
// ---------------------------------------------------------------------------

/// 桥自身的失败（不是 mux 协议失败）。
///
/// 对所有 Dart 调用都稳定、可枚举：同一状态下重复调用得到同一值。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxBridgeError {
    /// `retry_caps_micros` 为空。内核构造要求至少一档退避（调用方 bug，
    /// 由桥转成错误而不是 panic 跨 FFI）。
    EmptyRetryCaps,
    /// 该实例已经 `dispose`。`step` 在 disposed 之后永远返回它。
    Disposed,
}

// ---------------------------------------------------------------------------
// 配置
// ---------------------------------------------------------------------------

/// `MuxMachineConfig` 的跨桥形状，字段与 [`CoreMuxConfig`] 一一对应。
///
/// `ready_timeout_micros` / `ping_interval_micros` / `retry_caps_micros` 都是
/// 微秒；`ping_interval_micros` 只供壳层建 `openLink(options)`，内核不使用。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxConfig {
    pub ready_timeout_micros: u64,
    pub ping_interval_micros: u64,
    pub retry_caps_micros: Vec<u64>,
    pub auto_reconnect: bool,
    pub supports_uplink: bool,
}

impl From<ApiMuxConfig> for CoreMuxConfig {
    fn from(config: ApiMuxConfig) -> Self {
        Self::new(
            config.ready_timeout_micros,
            config.ping_interval_micros,
            config.retry_caps_micros,
            config.auto_reconnect,
            config.supports_uplink,
        )
    }
}

// ---------------------------------------------------------------------------
// 枚举与值类型
// ---------------------------------------------------------------------------

/// `MuxConnectionState`。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxConnectionState {
    Idle,
    Connecting,
    Connected,
    Reconnecting,
    Unauthorized,
    Closed,
}

impl From<ApiMuxConnectionState> for CoreMuxConnectionState {
    fn from(state: ApiMuxConnectionState) -> Self {
        match state {
            ApiMuxConnectionState::Idle => Self::Idle,
            ApiMuxConnectionState::Connecting => Self::Connecting,
            ApiMuxConnectionState::Connected => Self::Connected,
            ApiMuxConnectionState::Reconnecting => Self::Reconnecting,
            ApiMuxConnectionState::Unauthorized => Self::Unauthorized,
            ApiMuxConnectionState::Closed => Self::Closed,
        }
    }
}

impl From<CoreMuxConnectionState> for ApiMuxConnectionState {
    fn from(state: CoreMuxConnectionState) -> Self {
        match state {
            CoreMuxConnectionState::Idle => Self::Idle,
            CoreMuxConnectionState::Connecting => Self::Connecting,
            CoreMuxConnectionState::Connected => Self::Connected,
            CoreMuxConnectionState::Reconnecting => Self::Reconnecting,
            CoreMuxConnectionState::Unauthorized => Self::Unauthorized,
            CoreMuxConnectionState::Closed => Self::Closed,
        }
    }
}

/// 逻辑计时器用途。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxTimerPurpose {
    ReadyTimeout,
    RetryBackoff,
    WaiterTimeout,
}

impl From<ApiMuxTimerPurpose> for CoreMuxTimerPurpose {
    fn from(purpose: ApiMuxTimerPurpose) -> Self {
        match purpose {
            ApiMuxTimerPurpose::ReadyTimeout => Self::ReadyTimeout,
            ApiMuxTimerPurpose::RetryBackoff => Self::RetryBackoff,
            ApiMuxTimerPurpose::WaiterTimeout => Self::WaiterTimeout,
        }
    }
}

impl From<CoreMuxTimerPurpose> for ApiMuxTimerPurpose {
    fn from(purpose: CoreMuxTimerPurpose) -> Self {
        match purpose {
            CoreMuxTimerPurpose::ReadyTimeout => Self::ReadyTimeout,
            CoreMuxTimerPurpose::RetryBackoff => Self::RetryBackoff,
            CoreMuxTimerPurpose::WaiterTimeout => Self::WaiterTimeout,
        }
    }
}

/// 一次 effect 的执行结果。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxIoStatus {
    Ok,
    Failed,
}

impl From<ApiMuxIoStatus> for CoreMuxIoStatus {
    fn from(status: ApiMuxIoStatus) -> Self {
        match status {
            ApiMuxIoStatus::Ok => Self::Ok,
            ApiMuxIoStatus::Failed => Self::Failed,
        }
    }
}

impl From<CoreMuxIoStatus> for ApiMuxIoStatus {
    fn from(status: CoreMuxIoStatus) -> Self {
        match status {
            CoreMuxIoStatus::Ok => Self::Ok,
            CoreMuxIoStatus::Failed => Self::Failed,
        }
    }
}

/// 同步调用被拒绝（内核状态不变、动作列表为空）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxRejection {
    MuxClosed,
    StreamClosed,
    UnsupportedUplink,
}

impl From<ApiMuxRejection> for CoreMuxRejection {
    fn from(rejection: ApiMuxRejection) -> Self {
        match rejection {
            ApiMuxRejection::MuxClosed => Self::MuxClosed,
            ApiMuxRejection::StreamClosed => Self::StreamClosed,
            ApiMuxRejection::UnsupportedUplink => Self::UnsupportedUplink,
        }
    }
}

impl From<CoreMuxRejection> for ApiMuxRejection {
    fn from(rejection: CoreMuxRejection) -> Self {
        match rejection {
            CoreMuxRejection::MuxClosed => Self::MuxClosed,
            CoreMuxRejection::StreamClosed => Self::StreamClosed,
            CoreMuxRejection::UnsupportedUplink => Self::UnsupportedUplink,
        }
    }
}

/// 错误分类。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxErrorKind {
    Closed,
    Transport,
    Protocol,
    CarrierLost,
    Remote,
    Http,
    Refused,
    Unknown,
}

impl From<ApiMuxErrorKind> for CoreMuxErrorKind {
    fn from(kind: ApiMuxErrorKind) -> Self {
        match kind {
            ApiMuxErrorKind::Closed => Self::Closed,
            ApiMuxErrorKind::Transport => Self::Transport,
            ApiMuxErrorKind::Protocol => Self::Protocol,
            ApiMuxErrorKind::CarrierLost => Self::CarrierLost,
            ApiMuxErrorKind::Remote => Self::Remote,
            ApiMuxErrorKind::Http => Self::Http,
            ApiMuxErrorKind::Refused => Self::Refused,
            ApiMuxErrorKind::Unknown => Self::Unknown,
        }
    }
}

impl From<CoreMuxErrorKind> for ApiMuxErrorKind {
    fn from(kind: CoreMuxErrorKind) -> Self {
        match kind {
            CoreMuxErrorKind::Closed => Self::Closed,
            CoreMuxErrorKind::Transport => Self::Transport,
            CoreMuxErrorKind::Protocol => Self::Protocol,
            CoreMuxErrorKind::CarrierLost => Self::CarrierLost,
            CoreMuxErrorKind::Remote => Self::Remote,
            CoreMuxErrorKind::Http => Self::Http,
            CoreMuxErrorKind::Refused => Self::Refused,
            CoreMuxErrorKind::Unknown => Self::Unknown,
        }
    }
}

/// 跨边界的值：`Absent`（键不存在）与 `Ref(0)`（显式的对象表引用，Dart 侧
/// 可指向 `null`）是两种不同情况，绝不可互相折叠。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxPayload {
    Absent,
    Ref(u64),
}

impl From<ApiMuxPayload> for CoreMuxPayload {
    fn from(payload: ApiMuxPayload) -> Self {
        match payload {
            ApiMuxPayload::Absent => Self::Absent,
            ApiMuxPayload::Ref(reference) => Self::Ref(crate::mux_kernel::CoreMuxObjectRef::new(reference)),
        }
    }
}

impl From<CoreMuxPayload> for ApiMuxPayload {
    fn from(payload: CoreMuxPayload) -> Self {
        match payload {
            CoreMuxPayload::Absent => Self::Absent,
            CoreMuxPayload::Ref(reference) => Self::Ref(reference.get()),
        }
    }
}

/// 一次协议化失败。`details` / `cause` 只是对象表引用，原始 JSON 永不跨桥。
///
/// `code == None`（键缺席）与 `code == Some("")`（存在但为空串）保持不同。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxError {
    pub kind: ApiMuxErrorKind,
    pub message: String,
    pub code: Option<String>,
    pub http_status: Option<u16>,
    pub details: ApiMuxPayload,
    pub cause: ApiMuxPayload,
}

impl From<ApiMuxError> for CoreMuxError {
    fn from(error: ApiMuxError) -> Self {
        Self {
            kind: error.kind.into(),
            message: error.message,
            code: error.code,
            http_status: error.http_status,
            details: error.details.into(),
            cause: error.cause.into(),
        }
    }
}

impl From<CoreMuxError> for ApiMuxError {
    fn from(error: CoreMuxError) -> Self {
        Self {
            kind: error.kind.into(),
            message: error.message,
            code: error.code,
            http_status: error.http_status,
            details: error.details.into(),
            cause: error.cause.into(),
        }
    }
}

/// 一次已提交 ready 代次；`number` 从 1 开始。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxGenerationInfo {
    pub number: u64,
    pub client_id: String,
    pub home: String,
}

impl From<ApiMuxGenerationInfo> for CoreMuxGenerationInfo {
    fn from(info: ApiMuxGenerationInfo) -> Self {
        Self {
            number: info.number,
            client_id: info.client_id,
            home: info.home,
        }
    }
}

impl From<CoreMuxGenerationInfo> for ApiMuxGenerationInfo {
    fn from(info: CoreMuxGenerationInfo) -> Self {
        Self {
            number: info.number,
            client_id: info.client_id,
            home: info.home,
        }
    }
}

/// 已接受 `ready` 项的元数据。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxReadyInfo {
    pub client_id: String,
    pub home: String,
}

impl From<ApiMuxReadyInfo> for CoreMuxReadyInfo {
    fn from(info: ApiMuxReadyInfo) -> Self {
        Self {
            client_id: info.client_id,
            home: info.home,
        }
    }
}

impl From<CoreMuxReadyInfo> for ApiMuxReadyInfo {
    fn from(info: CoreMuxReadyInfo) -> Self {
        Self {
            client_id: info.client_id,
            home: info.home,
        }
    }
}

/// `$events` 项的协议分类。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApiMuxHostEventKind {
    Ready,
    ApprovalRequest,
    UserQuestionRequest,
    RequestCancelled,
    PendingUnknown,
    Other,
}

impl From<ApiMuxHostEventKind> for CoreMuxHostEventKind {
    fn from(kind: ApiMuxHostEventKind) -> Self {
        match kind {
            ApiMuxHostEventKind::Ready => Self::Ready,
            ApiMuxHostEventKind::ApprovalRequest => Self::ApprovalRequest,
            ApiMuxHostEventKind::UserQuestionRequest => Self::UserQuestionRequest,
            ApiMuxHostEventKind::RequestCancelled => Self::RequestCancelled,
            ApiMuxHostEventKind::PendingUnknown => Self::PendingUnknown,
            ApiMuxHostEventKind::Other => Self::Other,
        }
    }
}

impl From<CoreMuxHostEventKind> for ApiMuxHostEventKind {
    fn from(kind: CoreMuxHostEventKind) -> Self {
        match kind {
            CoreMuxHostEventKind::Ready => Self::Ready,
            CoreMuxHostEventKind::ApprovalRequest => Self::ApprovalRequest,
            CoreMuxHostEventKind::UserQuestionRequest => Self::UserQuestionRequest,
            CoreMuxHostEventKind::RequestCancelled => Self::RequestCancelled,
            CoreMuxHostEventKind::PendingUnknown => Self::PendingUnknown,
            CoreMuxHostEventKind::Other => Self::Other,
        }
    }
}

/// 已解析的 `$events` 项；`event_ref` 是原始事件体在对象表里的引用，
/// 事件体本身不跨桥。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxHostEvent {
    pub event_ref: u64,
    pub kind: ApiMuxHostEventKind,
    pub request_id: Option<String>,
    pub ready: Option<ApiMuxReadyInfo>,
}

impl From<ApiMuxHostEvent> for CoreMuxHostEvent {
    fn from(event: ApiMuxHostEvent) -> Self {
        Self {
            event_ref: crate::mux_kernel::CoreMuxObjectRef::new(event.event_ref),
            kind: event.kind.into(),
            request_id: event.request_id.map(crate::mux_kernel::CoreMuxRequestId::new),
            ready: event.ready.map(CoreMuxReadyInfo::from),
        }
    }
}

impl From<CoreMuxHostEvent> for ApiMuxHostEvent {
    fn from(event: CoreMuxHostEvent) -> Self {
        Self {
            event_ref: event.event_ref.get(),
            kind: event.kind.into(),
            request_id: event.request_id.map(|id| id.as_str().to_owned()),
            ready: event.ready.map(ApiMuxReadyInfo::from),
        }
    }
}

/// 一条已解码的入站 mux 帧。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApiMuxFrame {
    Item(ApiMuxPayload),
    End,
    Error(ApiMuxError),
    Host(ApiMuxHostEvent),
}

impl From<ApiMuxFrame> for CoreMuxFrame {
    fn from(frame: ApiMuxFrame) -> Self {
        match frame {
            ApiMuxFrame::Item(payload) => Self::Item(payload.into()),
            ApiMuxFrame::End => Self::End,
            ApiMuxFrame::Error(error) => Self::Error(error.into()),
            ApiMuxFrame::Host(event) => Self::Host(event.into()),
        }
    }
}

impl From<CoreMuxFrame> for ApiMuxFrame {
    fn from(frame: CoreMuxFrame) -> Self {
        match frame {
            CoreMuxFrame::Item(payload) => Self::Item(payload.into()),
            CoreMuxFrame::End => Self::End,
            CoreMuxFrame::Error(error) => Self::Error(error.into()),
            CoreMuxFrame::Host(event) => Self::Host(event.into()),
        }
    }
}

// ---------------------------------------------------------------------------
// 输入
// ---------------------------------------------------------------------------

/// 一次同步输入；每个变体都带壳层单调时钟读数（微秒）。
///
/// `never` 令 u64 保持原值：内核从不自己取时钟，桥也不做任何范围收窄。
#[derive(Debug, Clone, PartialEq)]
pub enum ApiMuxInput {
    ReadyRequested {
        now_micros: u64,
        waiter: u64,
        timeout_micros: Option<u64>,
    },
    WaiterTimedOut {
        now_micros: u64,
        waiter: u64,
    },
    ReconnectRequested {
        now_micros: u64,
    },
    CloseRequested {
        now_micros: u64,
    },
    OpenStreamRequested {
        now_micros: u64,
        stream: String,
        endpoint: String,
        payload: u64,
    },
    SendItemRequested {
        now_micros: u64,
        stream: String,
        value: u64,
    },
    EndUplinkRequested {
        now_micros: u64,
        stream: String,
    },
    CancelStreamRequested {
        now_micros: u64,
        stream: String,
    },
    LinkOpened {
        now_micros: u64,
        attempt: u64,
        link: u64,
    },
    LinkOpenFailed {
        now_micros: u64,
        attempt: u64,
        failure: ApiMuxError,
    },
    LinkStarted {
        now_micros: u64,
        link: u64,
        events_stream: String,
    },
    FrameReceived {
        now_micros: u64,
        link: u64,
        stream: String,
        frame: ApiMuxFrame,
    },
    LinkLost {
        now_micros: u64,
        link: u64,
        failure: ApiMuxError,
    },
    TimerFired {
        now_micros: u64,
        timer: u64,
    },
    JitterSampled {
        now_micros: u64,
        jitter: u64,
        sample: f64,
    },
    IoOutcome {
        now_micros: u64,
        effect: u64,
        status: ApiMuxIoStatus,
        failure: Option<ApiMuxError>,
    },
    ResolvePendingRequest {
        now_micros: u64,
        request_id: String,
        cancelled_event: u64,
    },
    /// 执行前认领一张票据：`claim == Some(true)` 才允许执行。
    ClaimAction {
        now_micros: u64,
        ticket: u64,
    },
    /// 本地投影（`PublishGeneration` / `PublishHostEvent`）执行完毕。
    ActionDone {
        now_micros: u64,
        ticket: u64,
    },
}

impl From<ApiMuxInput> for CoreMuxInput {
    fn from(input: ApiMuxInput) -> Self {
        match input {
            ApiMuxInput::ReadyRequested {
                now_micros,
                waiter,
                timeout_micros,
            } => Self::ReadyRequested {
                now_micros,
                waiter: crate::mux_kernel::CoreMuxWaiterId::new(waiter),
                timeout_micros,
            },
            ApiMuxInput::WaiterTimedOut {
                now_micros,
                waiter,
            } => Self::WaiterTimedOut {
                now_micros,
                waiter: crate::mux_kernel::CoreMuxWaiterId::new(waiter),
            },
            ApiMuxInput::ReconnectRequested { now_micros } => {
                Self::ReconnectRequested { now_micros }
            }
            ApiMuxInput::CloseRequested { now_micros } => Self::CloseRequested { now_micros },
            ApiMuxInput::OpenStreamRequested {
                now_micros,
                stream,
                endpoint,
                payload,
            } => Self::OpenStreamRequested {
                now_micros,
                stream: crate::mux_kernel::CoreMuxStreamId::new(stream),
                endpoint,
                payload: crate::mux_kernel::CoreMuxObjectRef::new(payload),
            },
            ApiMuxInput::SendItemRequested {
                now_micros,
                stream,
                value,
            } => Self::SendItemRequested {
                now_micros,
                stream: crate::mux_kernel::CoreMuxStreamId::new(stream),
                value: crate::mux_kernel::CoreMuxObjectRef::new(value),
            },
            ApiMuxInput::EndUplinkRequested { now_micros, stream } => Self::EndUplinkRequested {
                now_micros,
                stream: crate::mux_kernel::CoreMuxStreamId::new(stream),
            },
            ApiMuxInput::CancelStreamRequested { now_micros, stream } => {
                Self::CancelStreamRequested {
                    now_micros,
                    stream: crate::mux_kernel::CoreMuxStreamId::new(stream),
                }
            }
            ApiMuxInput::LinkOpened {
                now_micros,
                attempt,
                link,
            } => Self::LinkOpened {
                now_micros,
                attempt: crate::mux_kernel::CoreMuxAttemptToken::new(attempt),
                link: crate::mux_kernel::CoreMuxLinkToken::new(link),
            },
            ApiMuxInput::LinkOpenFailed {
                now_micros,
                attempt,
                failure,
            } => Self::LinkOpenFailed {
                now_micros,
                attempt: crate::mux_kernel::CoreMuxAttemptToken::new(attempt),
                failure: failure.into(),
            },
            ApiMuxInput::LinkStarted {
                now_micros,
                link,
                events_stream,
            } => Self::LinkStarted {
                now_micros,
                link: crate::mux_kernel::CoreMuxLinkToken::new(link),
                events_stream: crate::mux_kernel::CoreMuxStreamId::new(events_stream),
            },
            ApiMuxInput::FrameReceived {
                now_micros,
                link,
                stream,
                frame,
            } => Self::FrameReceived {
                now_micros,
                link: crate::mux_kernel::CoreMuxLinkToken::new(link),
                stream: crate::mux_kernel::CoreMuxStreamId::new(stream),
                frame: frame.into(),
            },
            ApiMuxInput::LinkLost {
                now_micros,
                link,
                failure,
            } => Self::LinkLost {
                now_micros,
                link: crate::mux_kernel::CoreMuxLinkToken::new(link),
                failure: failure.into(),
            },
            ApiMuxInput::TimerFired { now_micros, timer } => Self::TimerFired {
                now_micros,
                timer: crate::mux_kernel::CoreMuxTimerToken::new(timer),
            },
            ApiMuxInput::JitterSampled {
                now_micros,
                jitter,
                sample,
            } => Self::JitterSampled {
                now_micros,
                jitter: crate::mux_kernel::CoreMuxJitterToken::new(jitter),
                sample,
            },
            ApiMuxInput::IoOutcome {
                now_micros,
                effect,
                status,
                failure,
            } => Self::IoOutcome {
                now_micros,
                effect: crate::mux_kernel::CoreMuxEffectToken::new(effect),
                status: status.into(),
                failure: failure.map(CoreMuxError::from),
            },
            ApiMuxInput::ResolvePendingRequest {
                now_micros,
                request_id,
                cancelled_event,
            } => Self::ResolvePendingRequest {
                now_micros,
                request_id: crate::mux_kernel::CoreMuxRequestId::new(request_id),
                cancelled_event: crate::mux_kernel::CoreMuxObjectRef::new(cancelled_event),
            },
            ApiMuxInput::ClaimAction { now_micros, ticket } => Self::ClaimAction {
                now_micros,
                ticket: crate::mux_kernel::CoreMuxTicketToken::new(ticket),
            },
            ApiMuxInput::ActionDone { now_micros, ticket } => Self::ActionDone {
                now_micros,
                ticket: crate::mux_kernel::CoreMuxTicketToken::new(ticket),
            },
        }
    }
}

// ---------------------------------------------------------------------------
// 动作与 turn
// ---------------------------------------------------------------------------

/// 一条有序的内核指令。带票动作（`PublishGeneration` / `PublishHostEvent`）
/// 的票据号见其 `ticket` 字段（网络动作即其 `effect`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ApiMuxAction {
    PublishState(ApiMuxConnectionState),
    CommitGeneration(ApiMuxGenerationInfo),
    RevokeGeneration(u64),
    CompleteWaiter {
        waiter: u64,
        generation: ApiMuxGenerationInfo,
    },
    FailWaiter {
        waiter: u64,
        error: ApiMuxError,
    },
    OpenLink {
        attempt: u64,
        link: u64,
        effect: u64,
    },
    StartLink {
        link: u64,
        effect: u64,
    },
    OpenEvents {
        link: u64,
        stream: String,
        effect: u64,
    },
    CloseLink {
        link: u64,
        effect: u64,
        code: u16,
        reason: String,
    },
    OpenStream {
        link: u64,
        stream: String,
        endpoint: String,
        payload: u64,
        effect: u64,
    },
    SendItem {
        link: u64,
        stream: String,
        value: u64,
        effect: u64,
    },
    EndUplink {
        link: u64,
        stream: String,
        effect: u64,
    },
    CancelStream {
        link: u64,
        stream: String,
        effect: u64,
    },
    DeliverItem {
        stream: String,
        value: ApiMuxPayload,
    },
    FinishStream(String),
    FailStream {
        stream: String,
        error: ApiMuxError,
    },
    SampleJitter(u64),
    ArmTimer {
        timer: u64,
        deadline_micros: u64,
        purpose: ApiMuxTimerPurpose,
    },
    CancelTimer(u64),
    PublishGeneration {
        info: ApiMuxGenerationInfo,
        ticket: u64,
    },
    PublishHostEvent {
        event: u64,
        generation: Option<u64>,
        ticket: u64,
    },
    ReleaseObjects(Vec<u64>),
}

impl From<CoreMuxAction> for ApiMuxAction {
    fn from(action: CoreMuxAction) -> Self {
        match action {
            CoreMuxAction::PublishState(state) => Self::PublishState(state.into()),
            CoreMuxAction::CommitGeneration(info) => Self::CommitGeneration(info.into()),
            CoreMuxAction::RevokeGeneration(number) => Self::RevokeGeneration(number),
            CoreMuxAction::CompleteWaiter { waiter, generation } => Self::CompleteWaiter {
                waiter: waiter.0,
                generation: generation.into(),
            },
            CoreMuxAction::FailWaiter { waiter, error } => Self::FailWaiter {
                waiter: waiter.0,
                error: error.into(),
            },
            CoreMuxAction::OpenLink {
                attempt,
                link,
                effect,
            } => Self::OpenLink {
                attempt: attempt.get(),
                link: link.get(),
                effect: effect.get(),
            },
            CoreMuxAction::StartLink { link, effect } => Self::StartLink {
                link: link.get(),
                effect: effect.get(),
            },
            CoreMuxAction::OpenEvents {
                link,
                stream,
                effect,
            } => Self::OpenEvents {
                link: link.get(),
                stream: stream.0,
                effect: effect.get(),
            },
            CoreMuxAction::CloseLink {
                link,
                effect,
                code,
                reason,
            } => Self::CloseLink {
                link: link.get(),
                effect: effect.get(),
                code,
                reason,
            },
            CoreMuxAction::OpenStream {
                link,
                stream,
                endpoint,
                payload,
                effect,
            } => Self::OpenStream {
                link: link.get(),
                stream: stream.0,
                endpoint,
                payload: payload.get(),
                effect: effect.get(),
            },
            CoreMuxAction::SendItem {
                link,
                stream,
                value,
                effect,
            } => Self::SendItem {
                link: link.get(),
                stream: stream.0,
                value: value.get(),
                effect: effect.get(),
            },
            CoreMuxAction::EndUplink {
                link,
                stream,
                effect,
            } => Self::EndUplink {
                link: link.get(),
                stream: stream.0,
                effect: effect.get(),
            },
            CoreMuxAction::CancelStream {
                link,
                stream,
                effect,
            } => Self::CancelStream {
                link: link.get(),
                stream: stream.0,
                effect: effect.get(),
            },
            CoreMuxAction::DeliverItem { stream, value } => Self::DeliverItem {
                stream: stream.0,
                value: value.into(),
            },
            CoreMuxAction::FinishStream(stream) => Self::FinishStream(stream.0),
            CoreMuxAction::FailStream { stream, error } => Self::FailStream {
                stream: stream.0,
                error: error.into(),
            },
            CoreMuxAction::SampleJitter(jitter) => Self::SampleJitter(jitter.get()),
            CoreMuxAction::ArmTimer {
                timer,
                deadline_micros,
                purpose,
            } => Self::ArmTimer {
                timer: timer.get(),
                deadline_micros,
                purpose: purpose.into(),
            },
            CoreMuxAction::CancelTimer(timer) => Self::CancelTimer(timer.get()),
            CoreMuxAction::PublishGeneration { info, ticket } => Self::PublishGeneration {
                info: info.into(),
                ticket: ticket.get(),
            },
            CoreMuxAction::PublishHostEvent {
                event,
                generation,
                ticket,
            } => Self::PublishHostEvent {
                event: event.get(),
                generation,
                ticket: ticket.get(),
            },
            CoreMuxAction::ReleaseObjects(objects) => {
                Self::ReleaseObjects(objects.into_iter().map(|object| object.get()).collect())
            }
        }
    }
}

/// 一次 `step` 的结果。
///
/// `claim` 三态：`null` = 不是 claim turn；`false` = 票据已撤销，壳层跳过且
/// 不回 outcome；`true` = 唯一准入，立即执行。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxTurn {
    pub actions: Vec<ApiMuxAction>,
    pub rejection: Option<ApiMuxRejection>,
    pub claim: Option<bool>,
}

impl From<CoreMuxTurn> for ApiMuxTurn {
    fn from(turn: CoreMuxTurn) -> Self {
        Self {
            actions: turn.actions.into_iter().map(ApiMuxAction::from).collect(),
            rejection: turn.rejection.map(ApiMuxRejection::from),
            claim: turn.claim,
        }
    }
}

// ---------------------------------------------------------------------------
// 只读投影
// ---------------------------------------------------------------------------

/// 内核当前状态的完整只读投影（每次现读内核，桥不另存）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApiMuxProjection {
    pub phase: ApiMuxConnectionState,
    pub current_generation: Option<ApiMuxGenerationInfo>,
    pub last_ready_generation_number: u64,
    pub last_error: Option<ApiMuxError>,
    pub pending_requests: Vec<String>,
    pub is_closed: bool,
    pub is_disposed: bool,
    pub waiters_len: u64,
    pub pending_opens_len: u64,
}

// ---------------------------------------------------------------------------
// 桥
// ---------------------------------------------------------------------------

/// 一个 mux 状态机的 FFI 句柄；对 Dart 是 opaque 类。
///
/// 每个 `DshMux` 一个实例；实例之间不共享任何状态。内部只有一个
/// [`CoreMuxKernel`] 独占拥有关系。
#[flutter_rust_bridge::frb(opaque)]
pub struct MuxMachineBridge {
    inner: CoreMuxKernel,
}

impl MuxMachineBridge {
    /// 建一个内核。`retry_caps_micros` 为空是调用方 bug，这里转成
    /// [`ApiMuxBridgeError::EmptyRetryCaps`] 而不是让内核的 assert panic 跨 FFI。
    #[flutter_rust_bridge::frb(sync)]
    pub fn new(config: ApiMuxConfig) -> Result<Self, ApiMuxBridgeError> {
        if config.retry_caps_micros.is_empty() {
            return Err(ApiMuxBridgeError::EmptyRetryCaps);
        }
        Ok(Self {
            inner: CoreMuxKernel::new(config.into()),
        })
    }

    /// 推进一步，返回有序动作。同步、无 await。
    ///
    /// disposed 之后稳定返回 [`ApiMuxBridgeError::Disposed`]，绝不进入内核
    /// （内核在 disposed 上 step 是 panic 级调用方 bug）。
    #[flutter_rust_bridge::frb(sync)]
    pub fn step(&mut self, input: ApiMuxInput) -> Result<ApiMuxTurn, ApiMuxBridgeError> {
        if self.inner.is_disposed() {
            return Err(ApiMuxBridgeError::Disposed);
        }
        Ok(self.inner.step(input.into()).into())
    }

    /// 释放内核状态。幂等；不产生动作，也不把普通 `CloseRequested` 当 dispose。
    #[flutter_rust_bridge::frb(sync)]
    pub fn dispose(&mut self) {
        self.inner.dispose();
    }

    /// 完整只读投影：`DshMux` 读状态（phase/last_error/pending/generation 等）
    /// 全部来自内核真实 getter，没有第二份账本。
    #[flutter_rust_bridge::frb(sync)]
    pub fn projection(&self) -> ApiMuxProjection {
        ApiMuxProjection {
            phase: self.inner.phase().into(),
            current_generation: self.inner.current_generation().map(|info| info.clone().into()),
            last_ready_generation_number: self.inner.last_ready_generation_number(),
            last_error: self.inner.last_error().map(|error| error.clone().into()),
            pending_requests: self
                .inner
                .pending_requests()
                .map(str::to_owned)
                .collect(),
            is_closed: self.inner.is_closed(),
            is_disposed: self.inner.is_disposed(),
            waiters_len: self.inner.waiters_len() as u64,
            pending_opens_len: self.inner.pending_opens_len() as u64,
        }
    }

    /// 该代次是否仍是当前代次。执行 `PublishGeneration` / `PublishHostEvent`
    /// 前的校验与内核 claim 判据同一条件。
    #[flutter_rust_bridge::frb(sync)]
    pub fn is_generation_current(&self, number: u64) -> bool {
        self.inner.is_generation_current(number)
    }
}

// ---------------------------------------------------------------------------
// 单元测试（只覆盖本桥：真实转换 + 真实内核 step，不复制内核 34 条套件）
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    fn bridge() -> MuxMachineBridge {
        MuxMachineBridge::new(ApiMuxConfig {
            ready_timeout_micros: 15_000_000,
            ping_interval_micros: 15_000_000,
            retry_caps_micros: vec![500_000, 1_000_000],
            auto_reconnect: true,
            supports_uplink: false,
        })
        .expect("config accepted")
    }

    /// `Absent` 与 `Ref(0)` 不同，且合法的 ref 0 不被当空跳过。
    #[test]
    fn absent_and_reference_zero_stay_distinct() {
        assert_eq!(CoreMuxPayload::from(ApiMuxPayload::Absent), CoreMuxPayload::Absent);
        let zero = CoreMuxPayload::from(ApiMuxPayload::Ref(0));
        assert_eq!(zero, CoreMuxPayload::Ref(crate::mux_kernel::CoreMuxObjectRef::new(0)));
        assert_eq!(ApiMuxPayload::from(zero), ApiMuxPayload::Ref(0));
        assert_ne!(ApiMuxPayload::from(CoreMuxPayload::Absent), ApiMuxPayload::Ref(0));
    }

    /// `None` 与 `Some("")` 是两个不同的 wire 事实，往返后仍不同。
    #[test]
    fn empty_code_is_not_absent_code() {
        let absent = ApiMuxError {
            kind: ApiMuxErrorKind::Http,
            message: "no code".to_owned(),
            code: None,
            http_status: None,
            details: ApiMuxPayload::Absent,
            cause: ApiMuxPayload::Absent,
        };
        let empty = ApiMuxError {
            code: Some(String::new()),
            ..absent.clone()
        };
        let absent_back = ApiMuxError::from(CoreMuxError::from(absent.clone()));
        let empty_back = ApiMuxError::from(CoreMuxError::from(empty.clone()));
        assert_eq!(absent_back, absent);
        assert_eq!(empty_back, empty);
        assert_ne!(absent_back.code, empty_back.code);
        assert_eq!(empty_back.code, Some(String::new()));
        assert_eq!(empty_back.http_status, None);
    }

    /// u64 超过 2^53 与微秒读数都原样过桥（Dart 侧按 BigInt）。
    #[test]
    fn large_u64_and_micros_are_not_truncated() {
        let big: u64 = (1u64 << 53) + 1;
        let core: CoreMuxInput = ApiMuxInput::ActionDone {
            now_micros: u64::MAX - 1,
            ticket: big,
        }
        .into();
        assert_eq!(core.now_micros(), u64::MAX - 1);
        match core {
            CoreMuxInput::ActionDone { ticket, .. } => assert_eq!(ticket.get(), big),
            other => panic!("unexpected input: {other:?}"),
        }
        assert_eq!(
            ApiMuxAction::from(CoreMuxAction::RevokeGeneration(big)),
            ApiMuxAction::RevokeGeneration(big)
        );
        assert_eq!(
            ApiMuxAction::from(CoreMuxAction::ArmTimer {
                timer: crate::mux_kernel::CoreMuxTimerToken::new(big),
                deadline_micros: u64::MAX,
                purpose: CoreMuxTimerPurpose::ReadyTimeout,
            }),
            ApiMuxAction::ArmTimer {
                timer: big,
                deadline_micros: u64::MAX,
                purpose: ApiMuxTimerPurpose::ReadyTimeout,
            }
        );
    }

    /// claim 三态都保留；`ReleaseObjects` 永不被筛掉。
    #[test]
    fn claim_states_and_release_objects_survive() {
        let mut bridge = bridge();

        // ReadyRequested 会派发 OpenLink，票据号 == effect。
        let opened = bridge
            .step(ApiMuxInput::ReadyRequested {
                now_micros: 1,
                waiter: 7,
                timeout_micros: None,
            })
            .expect("not disposed");
        assert_eq!(opened.rejection, None);
        assert_eq!(opened.claim, None, "普通输入不是 claim turn");
        let ticket = match opened.actions.as_slice() {
            [ApiMuxAction::PublishState(ApiMuxConnectionState::Connecting), ApiMuxAction::OpenLink { effect, .. }] => *effect,
            other => panic!("unexpected actions: {other:?}"),
        };

        // 首次 claim 恰好准入一次。
        let granted = bridge
            .step(ApiMuxInput::ClaimAction {
                now_micros: 2,
                ticket,
            })
            .expect("not disposed");
        assert_eq!(granted.claim, Some(true));
        assert_eq!(granted.actions, Vec::<ApiMuxAction>::new());

        // 重复 claim 恒 false。
        let denied = bridge
            .step(ApiMuxInput::ClaimAction {
                now_micros: 3,
                ticket,
            })
            .expect("not disposed");
        assert_eq!(denied.claim, Some(false));

        // 普通 `CloseRequested` 走内核状态机（不是 dispose），phase 落到 Closed。
        let closing = bridge
            .step(ApiMuxInput::CloseRequested { now_micros: 4 })
            .expect("not disposed");
        assert_eq!(
            closing.actions.last(),
            Some(&ApiMuxAction::PublishState(ApiMuxConnectionState::Closed))
        );
        assert_eq!(bridge.projection().phase, ApiMuxConnectionState::Closed);
        assert!(!bridge.projection().is_disposed);
        // 关闭后被拒绝的 open 顺延到下一个 turn 释放；ReleaseObjects 原样出现。
        let rejected = bridge
            .step(ApiMuxInput::OpenStreamRequested {
                now_micros: 5,
                stream: "s1".to_owned(),
                endpoint: "mux".to_owned(),
                payload: 7,
            })
            .expect("not disposed");
        assert_eq!(rejected.rejection, Some(ApiMuxRejection::MuxClosed));
        assert!(rejected.actions.is_empty(), "拒绝 turn 不发动作");

        let settled = bridge
            .step(ApiMuxInput::ClaimAction {
                now_micros: 6,
                ticket: 999,
            })
            .expect("not disposed");
        assert_eq!(settled.claim, Some(false));
        assert_eq!(
            settled.actions,
            vec![ApiMuxAction::ReleaseObjects(vec![7])],
            "ReleaseObjects 不比较、不筛选 ref"
        );
    }

    /// disposed 之后 step 稳定报同一 typed 错误；dispose 幂等。
    #[test]
    fn step_after_dispose_is_a_stable_typed_error() {
        let mut bridge = bridge();
        bridge.dispose();
        bridge.dispose();
        assert!(bridge.projection().is_disposed);
        for now in [1u64, 2] {
            assert_eq!(
                bridge.step(ApiMuxInput::CloseRequested { now_micros: now }),
                Err(ApiMuxBridgeError::Disposed)
            );
        }
        assert_eq!(
            MuxMachineBridge::new(ApiMuxConfig {
                ready_timeout_micros: 1,
                ping_interval_micros: 1,
                retry_caps_micros: Vec::new(),
                auto_reconnect: false,
                supports_uplink: false,
            })
            .err(),
            Some(ApiMuxBridgeError::EmptyRetryCaps)
        );
    }
}
