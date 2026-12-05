//! Mux 纯 Rust 状态机核心：同步、无 I/O、无时钟、无 RNG、无 FRB 宏。
//!
//! 本合同对应 Dart 侧冻结契约 `packages/dsh_client/lib/src/mux_machine.dart`
//! 与真实行为 `packages/dsh_client/lib/src/mux.dart`。核心只做
//! `step(MuxInput) -> MuxTurn`：消费类型化输入，产出有序类型化动作；socket、
//! Completer、StreamController、UUID、真实 Timer、`Random`、`MuxObjectTable`
//! 全部留在 Dart 壳层。
//!
//! # 所有权划分（与 `mux_machine.dart:11-53` 一致）
//!
//! 内核持有：连接 phase、attempt/link/effect/timer/jitter token、首项 `ready`
//! 接受、代次号、重试计数与逻辑 deadline、waiter 成员、pending/opening/opened/
//! terminal 流、上行队列、pending 请求顺序。
//!
//! 壳层执行：`openLink` / `start` / `open` / `sendItem` / `endUplink` /
//! `cancel` / `close`，以及 `CommitGeneration` 的单一 Dart 实例、`Completer`
//! 完成、`MuxObjectTable` 的 ref 解析。
//!
//! # 首 ready 的既定动作次序（`mux.dart:428-450`，任务合同）
//!
//! ```text
//! CancelTimer(ready)          // mux.dart:433 `_readyTimer?.cancel()`
//! CommitGeneration(gen)       // 数值已在内核 +1（`mux.dart:437`）
//! PublishState(connected)     // mux.dart:438
//! CompleteWaiter * N          // mux.dart:439-442
//! OpenStream (第一个 pending)  // mux.dart:443-447，见下方串行泵差异
//! PublishGeneration(gen)      // mux.dart:448
//! PublishHostEvent(ready)     // mux.dart:449（receipt 由壳层投影生成）
//! ```
//!
//! # 动作票据（ticket）协议
//!
//! 动作列表是同步执行的，执行中的重入 `step` 会让列表里尚未执行的动作变旧：
//! 执行 `OpenStream(b)` 时可能同步取消 `a`，于是后面那条 `SendItem(a)` 失效；
//! 执行 wire `CancelStream(a)` 时可能连带取消 `b`，于是后面那条
//! `OpenStream(b, payload)` 失效且 payload 已被释放。内核撤不回已排队的动作，
//! 所以给每个「执行后可能变旧」的动作发一张票据，壳层执行前必须
//! `step(ClaimAction)`：
//!
//! - `claim == Some(true)`：现在执行，然后按种类结算。网络动作回
//!   `IoOutcome`（`OpenLink`/`StartLink` 还可用 `LinkOpened`/`LinkOpenFailed`/
//!   `LinkStarted` 结算），本地投影回 `ActionDone`。**一张票只 grant 一次**，
//!   重复 claim 一律拒绝。
//! - `claim == Some(false)`：**不要执行**，也不要回任何 outcome。内核已经撤销
//!   这张票，把它 pin 住的引用放进同一个 turn 的 `ReleaseObjects`。
//! - `claim == None`：这不是 claim turn。
//!
//! 票据与 effect 共用一个单调 u64 空间：网络动作的票据号就是它的 `effect`
//! （[`CoreMuxAction::ticket`] 直接从 `effect` 取，不另造 token）；只有本地投影
//! （`PublishGeneration`、`PublishHostEvent`）自带 `ticket` 字段。
//! `ReleaseObjects` 没有票据，任何路径都不得筛掉它。
//!
//! 票据在 Rust 侧只有 `Pending` / `Claimed` 两态。`Pending` 可以被撤销，撤销后
//! 旧 envelope 再 claim 一律拒绝；`Claimed` 表示 carrier 真的被调用了、结果未知，
//! 只能等它自己的结算输入，绝不再发一次。取消一条还没 claim 的 open 时，wire 上
//! 什么都没发生过，内核只本地终结；已 claim 的 open 才可能欠一次 wire cancel。
//!
//! `CloseLink` 是持久清理票：链路已经 retired 也照样 grant，否则物理 socket
//! 会泄漏。流终结投影（`DeliverItem` / `FinishStream` / `FailStream`）不设票：
//! 它们是已经提交的状态转移，流移出表也必须照常投递。
//!
//! 票据可以 pin 住一个引用（`OpenStream` 的 payload、`PublishHostEvent` 的
//! event）。pin 没撤销前，即使业务所有权已经释放，`ReleaseObjects` 也不会提前
//! 点名该引用；撤销或结算时才恰好释放一次。
//!
//! # 与 Dart 实现的精确差异（有意为之，均来自合同而非猜测）
//!
//! 1. `mux_machine.dart:647-653` 要求「前一个 open 的 `IoOutcome` 回来后才派发
//!    下一个排队 open」。Dart `_sendOpen` 是同步连发。本内核用串行 open 泵：
//!    ready 时只派发队首；每个 `IoOutcome` 结算后再派发下一个。`PublishGeneration`
//!    仍紧跟在队首 open 之后，保持「pending opens 先于 generation 广播」。
//! 2. 证书/协议失败时 Dart 先 `_handleLoss` 再 `link.close(...)`
//!    （`mux.dart:417-424`、`:383-389`、`:467-471`）。本内核先发 `CloseLink`
//!    再执行 loss 清理，这样 `CloseLink` 携带的 link token 在发出时仍然有效；
//!    loss 会 evict 该 token，之后同 link 的 outcome 一律被拒。
//! 3. `WaiterTimedOut` 的 `MuxError.message` 用
//!    `"no ready Host generation within <N>µs"`；Dart 原文是
//!    `'no ready Host generation within $timeout'`（`mux.dart:246`，Duration 的
//!    `toString`）。壳层可在映射时替换文案，`cause` 仍由壳层补 legacy 对象。
//! 4. `OpenEvents` 的 `IoOutcome::failed` 在 Dart 无对应分支（`link.open` 是
//!    同步 `void`）。本内核将其视为 `$events` 打开失败，走与
//!    `mux.dart:411-425` 相同的 4003 关闭路径。
//! 5. `OpenStream` 的 `IoOutcome::failed` 在 Dart 无对应分支。本内核把该流
//!    `FailStream` 后从表里移除（不重放），并继续泵下一个。
//! 6. `MuxError.details` / `cause` 只保存 `MuxObjectRef` 或 absent；`ReleaseObjects`
//!    由内核在最后一个引用它的动作之后同批发出，壳层不释放交给内核的 ref。
//! 7. `Unauthorized` 态下新的 `ReadyRequested` 一律 `FailWaiter`：Dart 的
//!    `ready()`（`mux.dart:240-248`）只在 `_lastError != null` 时才立即抛错，
//!    否则会再排一个 waiter 并重连一个已被明确拒绝的 endpoint。内核要求
//!    `Unauthorized` 是终态（对应 `_refuse`，`mux.dart:392-397`），不再发起连接。
//!
//! # 未迁移（仍在新内核范围之外，必须由后续 Wave 接线）
//!
//! - `lib.rs` 的 `mod mux_kernel;` 声明、FRB 桥与 `api/` 导出。本轮禁止修改
//!   共享文件，所以本文件当前不在 crate 编译单元内。
//! - Dart 侧接线（`mux.dart` 换用内核、carrier 适配、`MuxObjectTable` 绑定）。
//! - `MuxObjectTable` 本体、`DshCarrier`、trace、JSON 编解码、UUID 生成。
//!
//! # 不变量
//!
//! - `step` 同步返回；重入调用由调用方按调用顺序串行进入，内核每次进入即提交
//!   状态，不存在跨动作的可变借用，因此重入看到的是已提交状态。
//! - 旧 attempt/link/effect/timer 的迟到输入一律被拒，不得复活旧代次或旧流。
//! - 已派发的 open 绝不在新链路上重放；只有从未派发的排队 open 会在下一次
//!   accepted ready 时发送。
//! - 所有 token 自增与 deadline 相加都走 `checked_*`，溢出是显式 panic 或饱和，
//!   绝不静默 wrap。

#![forbid(unsafe_code)]

use std::collections::{BTreeSet, HashMap, VecDeque};

// ---------------------------------------------------------------------------
// Token 与 id
// ---------------------------------------------------------------------------

macro_rules! core_token {
    ($(#[$meta:meta])* $name:ident) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
        pub struct $name(pub u64);

        impl $name {
            pub const fn new(value: u64) -> Self {
                Self(value)
            }

            pub const fn get(self) -> u64 {
                self.0
            }
        }
    };
}

core_token!(
    /// 一个物理 link-open 尝试；由内核单调分配，从 1 开始。
    CoreMuxAttemptToken
);
core_token!(
    /// 一个被接受的物理链路实例；由内核单调分配，从 1 开始。
    CoreMuxLinkToken
);
core_token!(
    /// 一个已执行的 I/O effect，用于拒绝陈旧 `IoOutcome`。
    CoreMuxEffectToken
);
core_token!(
    /// 一个已武装的逻辑计时器。
    CoreMuxTimerToken
);
core_token!(
    /// 一次 jitter 采样请求。
    CoreMuxJitterToken
);
core_token!(
    /// 一个待执行动作的票据。与 effect 共用编号空间：网络动作的票据号就是它的
    /// `effect`，因此壳层不需要在一个动作里同时拿两个 token。
    CoreMuxTicketToken
);

/// `ready()` 产生的 waiter id（壳层登记，内核只记成员）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct CoreMuxWaiterId(pub u64);

impl CoreMuxWaiterId {
    pub const fn new(value: u64) -> Self {
        Self(value)
    }
}

/// 保留在 `MuxObjectTable` 中的一个对象 id。
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct CoreMuxObjectRef(pub u64);

impl CoreMuxObjectRef {
    pub const fn new(value: u64) -> Self {
        Self(value)
    }

    pub const fn get(self) -> u64 {
        self.0
    }
}

/// wire 逻辑流 id：Dart 生成的 RFC 4122 UUID 字符串。
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct CoreMuxStreamId(pub String);

impl CoreMuxStreamId {
    pub fn new(value: impl Into<String>) -> Self {
        Self(value.into())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// waterfall/approval/question 事件的 wire `eventId`。
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct CoreMuxRequestId(pub String);

impl CoreMuxRequestId {
    pub fn new(value: impl Into<String>) -> Self {
        Self(value.into())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

// ---------------------------------------------------------------------------
// 配置
// ---------------------------------------------------------------------------

/// `MuxMachineConfig`（`mux_machine.dart:101-129`）的 Rust 对偶。
///
/// `ready_timeout_micros` / `retry_caps_micros` 是微秒；
/// `ping_interval_micros` 只供壳层建 `openLink(options)`，内核不使用。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMuxConfig {
    pub ready_timeout_micros: u64,
    pub ping_interval_micros: u64,
    pub retry_caps_micros: Vec<u64>,
    pub auto_reconnect: bool,
    pub supports_uplink: bool,
}

impl CoreMuxConfig {
    /// 与 Dart 构造函数一致：`retryCaps` 至少一档，否则是调用方 bug。
    pub fn new(
        ready_timeout_micros: u64,
        ping_interval_micros: u64,
        retry_caps_micros: Vec<u64>,
        auto_reconnect: bool,
        supports_uplink: bool,
    ) -> Self {
        assert!(
            !retry_caps_micros.is_empty(),
            "retryCaps must have at least one tier"
        );
        Self {
            ready_timeout_micros,
            ping_interval_micros,
            retry_caps_micros,
            auto_reconnect,
            supports_uplink,
        }
    }
}

// ---------------------------------------------------------------------------
// 枚举与值类型
// ---------------------------------------------------------------------------

/// `MuxConnectionState`（`mux_machine.dart:132`）1:1 映射到
/// legacy `DshConnectionState`。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreMuxConnectionState {
    Idle,
    Connecting,
    Connected,
    Reconnecting,
    Unauthorized,
    Closed,
}

/// 逻辑计时器用途（`mux_machine.dart:137`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreMuxTimerPurpose {
    ReadyTimeout,
    RetryBackoff,
    WaiterTimeout,
}

/// 一次 effect 的执行结果（`mux_machine.dart:140`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreMuxIoStatus {
    Ok,
    Failed,
}

/// 同步 API 拒绝（`mux_machine.dart:96`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreMuxRejection {
    MuxClosed,
    StreamClosed,
    UnsupportedUplink,
}

/// 错误分类（`mux_machine.dart:197-208`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreMuxErrorKind {
    Closed,
    Transport,
    Protocol,
    CarrierLost,
    Remote,
    Http,
    Refused,
    Unknown,
}

/// 跨边界的值：缺席与显式 JSON `null` 是两种不同情况
/// （`mux_machine.dart:177-192`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum CoreMuxPayload {
    #[default]
    Absent,
    Ref(CoreMuxObjectRef),
}

/// 协议化的一次失败 + 原始对象引用（`mux_machine.dart:213-242`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMuxError {
    pub kind: CoreMuxErrorKind,
    pub message: String,
    pub code: Option<String>,
    pub http_status: Option<u16>,
    pub details: CoreMuxPayload,
    pub cause: CoreMuxPayload,
}

impl CoreMuxError {
    pub fn new(kind: CoreMuxErrorKind, message: impl Into<String>) -> Self {
        Self {
            kind,
            message: message.into(),
            code: None,
            http_status: None,
            details: CoreMuxPayload::Absent,
            cause: CoreMuxPayload::Absent,
        }
    }

    /// `MuxError.isUnauthorized`（`mux_machine.dart:240-241`）。
    pub fn is_unauthorized(&self) -> bool {
        self.kind == CoreMuxErrorKind::Refused
            || (self.kind == CoreMuxErrorKind::Http
                && matches!(self.http_status, Some(401) | Some(403)))
    }

    fn each_ref(&self, mut visit: impl FnMut(CoreMuxObjectRef)) {
        if let CoreMuxPayload::Ref(value) = self.details {
            visit(value);
        }
        if let CoreMuxPayload::Ref(value) = self.cause {
            visit(value);
        }
    }
}

fn error_closed() -> CoreMuxError {
    CoreMuxError::new(CoreMuxErrorKind::Closed, "mux closed")
}

fn error_carrier_lost(message: impl Into<String>) -> CoreMuxError {
    CoreMuxError::new(CoreMuxErrorKind::CarrierLost, message)
}

fn error_transport(message: impl Into<String>) -> CoreMuxError {
    CoreMuxError::new(CoreMuxErrorKind::Transport, message)
}

fn error_protocol(message: impl Into<String>) -> CoreMuxError {
    CoreMuxError::new(CoreMuxErrorKind::Protocol, message)
}

/// 一次已提交 ready 代次（`mux_machine.dart:246-253`）。`number` 从 1 开始。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMuxGenerationInfo {
    pub number: u64,
    pub client_id: String,
    pub home: String,
}

/// 已接受 `ready` 项的元数据（`mux_machine.dart:256-261`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMuxReadyInfo {
    pub client_id: String,
    pub home: String,
}

/// `$events` 项的协议分类（`mux_machine.dart:265-286`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CoreMuxHostEventKind {
    Ready,
    ApprovalRequest,
    UserQuestionRequest,
    RequestCancelled,
    PendingUnknown,
    Other,
}

/// 已解析的 `$events` 项 + 内核需要的协议元数据
/// （`mux_machine.dart:289-312`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMuxHostEvent {
    pub event_ref: CoreMuxObjectRef,
    pub kind: CoreMuxHostEventKind,
    pub request_id: Option<CoreMuxRequestId>,
    pub ready: Option<CoreMuxReadyInfo>,
}

/// 一条已解码的入站 mux 帧（`mux_machine.dart:315-343`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CoreMuxFrame {
    /// `{type: item}`，保留缺席/显式 null 的区别。
    Item(CoreMuxPayload),
    /// `{type: end}`。
    End,
    /// `{type: error}`，details/cause 保持引用。
    Error(CoreMuxError),
    /// 已解析的 `$events` 项。
    Host(CoreMuxHostEvent),
}

// ---------------------------------------------------------------------------
// 输入
// ---------------------------------------------------------------------------

/// 一次同步输入（`mux_machine.dart:349-535`）。每个输入都带壳层单调时钟读数
/// （微秒），内核从不自己取时钟。
///
/// 不实现 `Eq`：`JitterSampled::sample` 是 `f64`（合同里是 `double`）。
#[derive(Debug, Clone, PartialEq)]
pub enum CoreMuxInput {
    ReadyRequested {
        now_micros: u64,
        waiter: CoreMuxWaiterId,
        timeout_micros: Option<u64>,
    },
    WaiterTimedOut {
        now_micros: u64,
        waiter: CoreMuxWaiterId,
    },
    ReconnectRequested {
        now_micros: u64,
    },
    CloseRequested {
        now_micros: u64,
    },
    OpenStreamRequested {
        now_micros: u64,
        stream: CoreMuxStreamId,
        endpoint: String,
        payload: CoreMuxObjectRef,
    },
    SendItemRequested {
        now_micros: u64,
        stream: CoreMuxStreamId,
        value: CoreMuxObjectRef,
    },
    EndUplinkRequested {
        now_micros: u64,
        stream: CoreMuxStreamId,
    },
    CancelStreamRequested {
        now_micros: u64,
        stream: CoreMuxStreamId,
    },
    LinkOpened {
        now_micros: u64,
        attempt: CoreMuxAttemptToken,
        link: CoreMuxLinkToken,
    },
    LinkOpenFailed {
        now_micros: u64,
        attempt: CoreMuxAttemptToken,
        failure: CoreMuxError,
    },
    LinkStarted {
        now_micros: u64,
        link: CoreMuxLinkToken,
        events_stream: CoreMuxStreamId,
    },
    FrameReceived {
        now_micros: u64,
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        frame: CoreMuxFrame,
    },
    LinkLost {
        now_micros: u64,
        link: CoreMuxLinkToken,
        failure: CoreMuxError,
    },
    TimerFired {
        now_micros: u64,
        timer: CoreMuxTimerToken,
    },
    JitterSampled {
        now_micros: u64,
        jitter: CoreMuxJitterToken,
        sample: f64,
    },
    IoOutcome {
        now_micros: u64,
        effect: CoreMuxEffectToken,
        status: CoreMuxIoStatus,
        failure: Option<CoreMuxError>,
    },
    ResolvePendingRequest {
        now_micros: u64,
        request_id: CoreMuxRequestId,
        cancelled_event: CoreMuxObjectRef,
    },
    /// 执行前认领一张票据。`claim == Some(true)` 表示现在可以执行该动作，
    /// `Some(false)` 表示内核已撤销它，壳层必须跳过。
    ClaimAction {
        now_micros: u64,
        ticket: CoreMuxTicketToken,
    },
    /// 本地投影（`PublishGeneration` / `PublishHostEvent`）执行完毕。
    ///
    /// 只结算 `settlement == ActionDone` 的票据；网络动作只认 `IoOutcome` /
    /// `LinkOpened` / `LinkOpenFailed` / `LinkStarted`，两者绝不重复结算。
    ActionDone {
        now_micros: u64,
        ticket: CoreMuxTicketToken,
    },
}

impl CoreMuxInput {
    pub fn now_micros(&self) -> u64 {
        match self {
            Self::ReadyRequested { now_micros, .. }
            | Self::WaiterTimedOut { now_micros, .. }
            | Self::ReconnectRequested { now_micros }
            | Self::CloseRequested { now_micros }
            | Self::OpenStreamRequested { now_micros, .. }
            | Self::SendItemRequested { now_micros, .. }
            | Self::EndUplinkRequested { now_micros, .. }
            | Self::CancelStreamRequested { now_micros, .. }
            | Self::LinkOpened { now_micros, .. }
            | Self::LinkOpenFailed { now_micros, .. }
            | Self::LinkStarted { now_micros, .. }
            | Self::FrameReceived { now_micros, .. }
            | Self::LinkLost { now_micros, .. }
            | Self::TimerFired { now_micros, .. }
            | Self::JitterSampled { now_micros, .. }
            | Self::IoOutcome { now_micros, .. }
            | Self::ResolvePendingRequest { now_micros, .. }
            | Self::ClaimAction { now_micros, .. }
            | Self::ActionDone { now_micros, .. } => *now_micros,
        }
    }
}

// ---------------------------------------------------------------------------
// 动作
// ---------------------------------------------------------------------------

/// 一条有序的内核指令（`mux_machine.dart:541-775`）。壳层严格按列表顺序同步
/// 执行，不得合并、重排或延后。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CoreMuxAction {
    PublishState(CoreMuxConnectionState),
    CommitGeneration(CoreMuxGenerationInfo),
    RevokeGeneration(u64),
    CompleteWaiter {
        waiter: CoreMuxWaiterId,
        generation: CoreMuxGenerationInfo,
    },
    FailWaiter {
        waiter: CoreMuxWaiterId,
        error: CoreMuxError,
    },
    OpenLink {
        attempt: CoreMuxAttemptToken,
        link: CoreMuxLinkToken,
        effect: CoreMuxEffectToken,
    },
    StartLink {
        link: CoreMuxLinkToken,
        effect: CoreMuxEffectToken,
    },
    OpenEvents {
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        effect: CoreMuxEffectToken,
    },
    CloseLink {
        link: CoreMuxLinkToken,
        effect: CoreMuxEffectToken,
        code: u16,
        reason: String,
    },
    OpenStream {
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        endpoint: String,
        payload: CoreMuxObjectRef,
        effect: CoreMuxEffectToken,
    },
    SendItem {
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        value: CoreMuxObjectRef,
        effect: CoreMuxEffectToken,
    },
    EndUplink {
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        effect: CoreMuxEffectToken,
    },
    CancelStream {
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        effect: CoreMuxEffectToken,
    },
    DeliverItem {
        stream: CoreMuxStreamId,
        value: CoreMuxPayload,
    },
    FinishStream(CoreMuxStreamId),
    FailStream {
        stream: CoreMuxStreamId,
        error: CoreMuxError,
    },
    SampleJitter(CoreMuxJitterToken),
    ArmTimer {
        timer: CoreMuxTimerToken,
        deadline_micros: u64,
        purpose: CoreMuxTimerPurpose,
    },
    CancelTimer(CoreMuxTimerToken),
    PublishGeneration {
        info: CoreMuxGenerationInfo,
        /// 见 [`CoreMuxKernel::is_generation_current`]；壳层执行前必须 claim。
        ticket: CoreMuxTicketToken,
    },
    /// 发布一个宿主机事件；`event` 必须在壳层执行本动作时解析
    /// （`mux_machine.dart:759-765`）。
    ///
    /// `generation` 是该事件所属的代次（`None` = 与代次无关的本地 receipt）。
    /// `ticket` 绑定该代次：执行前 claim，嵌套 loss/close 会撤销它。
    PublishHostEvent {
        event: CoreMuxObjectRef,
        generation: Option<u64>,
        /// 本地投影票据；claim 通过后壳层执行，执行完回 `ActionDone`。
        ticket: CoreMuxTicketToken,
    },
    ReleaseObjects(Vec<CoreMuxObjectRef>),
}

/// 票据种类：既决定 claim 时的有效性判据，也决定用哪种输入结算。
#[derive(Debug, Clone, PartialEq, Eq)]
enum TicketKind {
    OpenLink { attempt: CoreMuxAttemptToken },
    StartLink { link: CoreMuxLinkToken },
    OpenEvents { link: CoreMuxLinkToken },
    /// 持久清理票：链路 retired 也照样 grant（socket 必须被关掉）。
    CloseLink,
    OpenStream {
        link: CoreMuxLinkToken,
        stream: String,
    },
    SendItem {
        link: CoreMuxLinkToken,
        stream: String,
    },
    EndUplink {
        link: CoreMuxLinkToken,
        stream: String,
    },
    CancelStream {
        link: CoreMuxLinkToken,
        stream: String,
    },
    PublishGeneration { number: u64 },
    PublishHostEvent { generation: Option<u64> },
}

/// 一张已发出、尚未结算的票据。`claimed` 之后不能再被撤销：
/// carrier 已经真的被调用，结果未知，只能等它自己的结算输入。
#[derive(Debug, Clone, PartialEq, Eq)]
struct TicketEntry {
    kind: TicketKind,
    pins: Vec<CoreMuxObjectRef>,
    claimed: bool,
}

impl CoreMuxAction {
    /// 该动作的票据；`None` 表示它是已提交的状态转移，不允许被筛掉。
    pub fn ticket(&self) -> Option<CoreMuxTicketToken> {
        match self {
            CoreMuxAction::OpenLink { effect, .. }
            | CoreMuxAction::StartLink { effect, .. }
            | CoreMuxAction::OpenEvents { effect, .. }
            | CoreMuxAction::CloseLink { effect, .. }
            | CoreMuxAction::OpenStream { effect, .. }
            | CoreMuxAction::SendItem { effect, .. }
            | CoreMuxAction::EndUplink { effect, .. }
            | CoreMuxAction::CancelStream { effect, .. } => Some(CoreMuxTicketToken(effect.get())),
            CoreMuxAction::PublishGeneration { ticket, .. }
            | CoreMuxAction::PublishHostEvent { ticket, .. } => Some(*ticket),
            CoreMuxAction::PublishState(_)
            | CoreMuxAction::CommitGeneration(_)
            | CoreMuxAction::RevokeGeneration(_)
            | CoreMuxAction::CompleteWaiter { .. }
            | CoreMuxAction::FailWaiter { .. }
            | CoreMuxAction::DeliverItem { .. }
            | CoreMuxAction::FinishStream(_)
            | CoreMuxAction::FailStream { .. }
            | CoreMuxAction::SampleJitter(_)
            | CoreMuxAction::ArmTimer { .. }
            | CoreMuxAction::CancelTimer(_)
            | CoreMuxAction::ReleaseObjects(_) => None,
        }
    }
}

/// 一次 `step` 的结果（`mux_machine.dart:79-89`）。拒绝时动作列表必为空，
/// 内核状态不变。
///
/// `claim` 只有 `ClaimAction` 这一种输入会置位：`Some(true)` 表示这张票现在
/// 可以执行，`Some(false)` 表示内核已撤销它，壳层必须跳过（不得回 outcome）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMuxTurn {
    pub actions: Vec<CoreMuxAction>,
    pub rejection: Option<CoreMuxRejection>,
    pub claim: Option<bool>,
}

impl CoreMuxTurn {
    fn claimed_opt(claim: Option<bool>, actions: Vec<CoreMuxAction>) -> Self {
        Self {
            actions,
            rejection: None,
            claim,
        }
    }

    fn rejected(rejection: CoreMuxRejection) -> Self {
        Self {
            actions: Vec::new(),
            rejection: Some(rejection),
            claim: None,
        }
    }
}

// ---------------------------------------------------------------------------
// 内部状态
// ---------------------------------------------------------------------------

/// 一条逻辑流的派发状态。`Opened` 只在 `IoOutcome::ok` 之后成立
/// （`mux_machine.dart:647-653`），不是 Dart 里 `link.open` 返回就置位的
/// `_opened`（`mux.dart:531`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum StreamState {
    /// 已登记、从未派发；可跨链路保留并补发。
    Queued,
    /// 已派发 `OpenStream`，结果未知；绝不重放。
    Opening,
    /// `IoOutcome::ok` 已回灌，可发上行。
    Opened,
}

/// 排队中的上行帧。
#[derive(Debug, Clone, PartialEq, Eq)]
enum UplinkEntry {
    Item(CoreMuxObjectRef),
    End,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct StreamEntry {
    state: StreamState,
    endpoint: String,
    /// 排队/派发期间持有，`Opened` 或移除时释放。
    payload: Option<CoreMuxObjectRef>,
    uplink: VecDeque<UplinkEntry>,
    /// 已派发 `OpenStream` 的 effect；用于匹配 `IoOutcome`。
    open_effect: Option<CoreMuxEffectToken>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct LiveLink {
    link: CoreMuxLinkToken,
    started: bool,
    /// 已派发 `StartLink` 的 effect，`LinkStarted` 或失败结果送达后清空。
    start_effect: Option<CoreMuxEffectToken>,
    events_stream: Option<CoreMuxStreamId>,
    events_open_effect: Option<CoreMuxEffectToken>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct PendingAttempt {
    attempt: CoreMuxAttemptToken,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct WaiterEntry {
    id: CoreMuxWaiterId,
    timer: Option<CoreMuxTimerToken>,
    timeout_micros: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct PendingJitter {
    jitter: CoreMuxJitterToken,
    cap_micros: u64,
}

// ---------------------------------------------------------------------------
// 内核
// ---------------------------------------------------------------------------

/// 纯同步 Mux 状态机。一个 `DshMux` 一个实例；不做 I/O、不 await、不取时钟、
/// 不取随机数。
pub struct CoreMuxKernel {
    config: CoreMuxConfig,

    phase: CoreMuxConnectionState,
    ever_connected: bool,
    running: bool,
    closed: bool,
    disposed: bool,

    /// 重试档位索引（Dart `_attempt`）；accepted ready 时归零。
    retry_index: u32,
    pending_attempt: Option<PendingAttempt>,
    link: Option<LiveLink>,

    current_generation: Option<CoreMuxGenerationInfo>,
    /// 已接受 ready 的历史计数（Dart `_generationCounter`），跨断线/关闭保留。
    last_generation_number: u64,
    last_error: Option<CoreMuxError>,

    /// 统一流表：Queued / Opening / Opened 都在这里。
    streams: HashMap<String, StreamEntry>,
    /// 未派发的 open，按请求顺序（Dart `_pendingOpens` 的插入序）。
    pending_opens: Vec<String>,
    /// 已派发流的 open 顺序（Dart `_streams` 的插入序，loss 时按此失败）。
    stream_order: Vec<String>,
    /// 串行 open 泵：当前已派发、等 `IoOutcome` 的流。
    open_in_flight: Option<String>,
    /// 已派发上行 effect（`SendItem`/`EndUplink`/`CancelStream`）→ 所属流。
    /// 结果失败时据此终结该流；成功或流已消失的结果立即从中移除。
    wire_effects: HashMap<u64, CoreMuxStreamId>,
    /// 已派发、但流先被移除（取消 / 下行终结 / loss）的 `OpenStream` effect。
    /// 泵必须等它的结果回来才能派下一条（`mux_machine.dart:647-653`），
    /// 结果到达时只推进泵、绝不重放。
    orphaned_open_effects: BTreeSet<u64>,
    /// 当前代次里的 pending 请求 id，保留首次到达位置（Dart Map 插入序）。
    pending_requests: Vec<String>,

    waiters: Vec<WaiterEntry>,

    ready_timer: Option<CoreMuxTimerToken>,
    retry_timer: Option<CoreMuxTimerToken>,
    pending_jitter: Option<PendingJitter>,

    next_attempt: u64,
    next_link: u64,
    next_effect: u64,
    next_timer: u64,
    next_jitter: u64,

    /// 内核当前持有的 ref 及其所有权计数。每个业务 owner 或票据 pin 各占一份，
    /// 只有计数归零时才进入 `pending_release`，因此同一对象被多处持有时仍恰好
    /// 释放一次。
    ref_counts: HashMap<u64, u32>,
    pending_release: Vec<CoreMuxObjectRef>,
    /// 被拒绝的 API 调用不能在同一个 turn 里发动作（合同 assert），
    /// 这些 ref 顺延到下一个 turn 释放。
    deferred_release: Vec<CoreMuxObjectRef>,

    /// 已发出、尚未结算的动作票据。
    tickets: HashMap<u64, TicketEntry>,
}

impl CoreMuxKernel {
    pub fn new(config: CoreMuxConfig) -> Self {
        Self {
            config,
            phase: CoreMuxConnectionState::Idle,
            ever_connected: false,
            running: false,
            closed: false,
            disposed: false,
            retry_index: 0,
            pending_attempt: None,
            link: None,
            current_generation: None,
            last_generation_number: 0,
            last_error: None,
            streams: HashMap::new(),
            pending_opens: Vec::new(),
            stream_order: Vec::new(),
            open_in_flight: None,
            wire_effects: HashMap::new(),
            orphaned_open_effects: BTreeSet::new(),
            pending_requests: Vec::new(),
            waiters: Vec::new(),
            ready_timer: None,
            retry_timer: None,
            pending_jitter: None,
            next_attempt: 1,
            next_link: 1,
            next_effect: 1,
            next_timer: 1,
            next_jitter: 1,
            ref_counts: HashMap::new(),
            pending_release: Vec::new(),
            deferred_release: Vec::new(),
            tickets: HashMap::new(),
        }
    }

    /// 释放内核状态。不产生动作；之后调用 [`step`](Self::step) 是调用方 bug。
    pub fn dispose(&mut self) {
        self.disposed = true;
        self.pending_attempt = None;
        self.link = None;
        self.current_generation = None;
        self.last_error = None;
        self.streams.clear();
        self.pending_opens.clear();
        self.stream_order.clear();
        self.open_in_flight = None;
        self.wire_effects.clear();
        self.orphaned_open_effects.clear();
        self.pending_requests.clear();
        self.waiters.clear();
        self.ready_timer = None;
        self.retry_timer = None;
        self.pending_jitter = None;
        self.ref_counts.clear();
        self.pending_release.clear();
        self.deferred_release.clear();
        self.tickets.clear();
    }

    // -- 只读投影 ---------------------------------------------------------

    pub fn phase(&self) -> CoreMuxConnectionState {
        self.phase
    }

    pub fn current_generation(&self) -> Option<&CoreMuxGenerationInfo> {
        self.current_generation.as_ref()
    }

    pub fn last_ready_generation_number(&self) -> u64 {
        self.last_generation_number
    }

    pub fn last_error(&self) -> Option<&CoreMuxError> {
        self.last_error.as_ref()
    }

    pub fn pending_requests(&self) -> impl Iterator<Item = &str> {
        self.pending_requests.iter().map(String::as_str)
    }

    pub fn is_closed(&self) -> bool {
        self.closed
    }

    pub fn is_disposed(&self) -> bool {
        self.disposed
    }

    pub fn waiters_len(&self) -> usize {
        self.waiters.len()
    }

    pub fn pending_opens_len(&self) -> usize {
        self.pending_opens.len()
    }

    /// 该代次是否仍是当前代次。
    ///
    /// 桥接层在执行 `PublishGeneration` / `PublishHostEvent` 前必须调用一次：
    /// 同一 turn 里先排队的 `OpenStream` 在壳层执行时可能同步触发
    /// `LinkLost`，嵌套 turn 已经撤销这一代（`mux_machine.dart:541-554`）；
    /// 内核撤不回已排队的动作，只能把代次号绑在动作上让壳层校验，失效就
    /// 跳过广播（ref 仍由本 turn 末尾的 `ReleaseObjects` 回收）。
    pub fn is_generation_current(&self, number: u64) -> bool {
        self.current_generation
            .as_ref()
            .is_some_and(|generation| generation.number == number)
    }

    // -- token 分配 -------------------------------------------------------

    fn new_effect(&mut self) -> CoreMuxEffectToken {
        let token = CoreMuxEffectToken(self.next_effect);
        self.next_effect = self
            .next_effect
            .checked_add(1)
            .expect("effect token space exhausted");
        token
    }

    fn new_timer(&mut self) -> CoreMuxTimerToken {
        let token = CoreMuxTimerToken(self.next_timer);
        self.next_timer = self
            .next_timer
            .checked_add(1)
            .expect("timer token space exhausted");
        token
    }

    fn new_jitter(&mut self) -> CoreMuxJitterToken {
        let token = CoreMuxJitterToken(self.next_jitter);
        self.next_jitter = self
            .next_jitter
            .checked_add(1)
            .expect("jitter token space exhausted");
        token
    }

    // -- ref 账本 ---------------------------------------------------------

    /// 登记一份所有权。业务 owner 与票据 pin 各占一份。
    fn own(&mut self, value: CoreMuxObjectRef) {
        *self.ref_counts.entry(value.get()).or_insert(0) += 1;
    }

    /// 放弃一份所有权；最后一 owner 归零时才进入待释放队列。
    fn release(&mut self, value: CoreMuxObjectRef) {
        let Some(count) = self.ref_counts.get_mut(&value.get()) else {
            return;
        };
        if *count > 1 {
            *count -= 1;
            return;
        }
        self.ref_counts.remove(&value.get());
        self.pending_release.push(value);
    }

    /// 拒绝路径：动作列表必须为空，ref 只能顺延到下一个 turn 释放。
    fn defer_release(&mut self, value: CoreMuxObjectRef) {
        self.ref_counts.remove(&value.get());
        self.deferred_release.push(value);
    }

    fn own_error(&mut self, error: &CoreMuxError) {
        let mut refs = Vec::new();
        error.each_ref(|value| refs.push(value));
        for value in refs {
            self.own(value);
        }
    }

    fn release_error(&mut self, error: &CoreMuxError) {
        let mut refs = Vec::new();
        error.each_ref(|value| refs.push(value));
        for value in refs {
            self.release(value);
        }
    }

    /// 输入携带、内核不保留的可选错误：先登记所有权再立刻释放。
    /// 未登记时 `release` 是静默 no-op，会让壳层交出的 ref 永久泄漏
    /// （`mux_machine.dart:349-356`）。
    fn release_optional_error(&mut self, error: &Option<CoreMuxError>) {
        if let Some(error) = error {
            self.own_error(error);
            self.release_error(error);
        }
    }

    /// 替换 `last_error`：旧错误的引用先释放，新错误保持可达。
    fn set_last_error(&mut self, error: CoreMuxError) {
        if let Some(previous) = self.last_error.take() {
            self.release_error(&previous);
        }
        self.own_error(&error);
        self.last_error = Some(error);
    }

    fn own_frame(&mut self, frame: &CoreMuxFrame) {
        match frame {
            CoreMuxFrame::Item(CoreMuxPayload::Ref(value)) => self.own(*value),
            CoreMuxFrame::Item(CoreMuxPayload::Absent) | CoreMuxFrame::End => {}
            CoreMuxFrame::Error(error) => self.own_error(error),
            CoreMuxFrame::Host(event) => self.own(event.event_ref),
        }
    }

    fn release_frame(&mut self, frame: &CoreMuxFrame) {
        match frame {
            CoreMuxFrame::Item(CoreMuxPayload::Ref(value)) => self.release(*value),
            CoreMuxFrame::Item(CoreMuxPayload::Absent) | CoreMuxFrame::End => {}
            CoreMuxFrame::Error(error) => self.release_error(error),
            CoreMuxFrame::Host(event) => self.release(event.event_ref),
        }
    }

    // -- 票据 -------------------------------------------------------------

    /// 为已经拿到的网络 effect 登记票据（票据号 == effect 号）。
    fn register_ticket(
        &mut self,
        ticket: CoreMuxTicketToken,
        kind: TicketKind,
        pins: Vec<CoreMuxObjectRef>,
    ) {
        for pin in &pins {
            self.own(*pin);
        }
        self.tickets.insert(
            ticket.get(),
            TicketEntry {
                kind,
                pins,
                claimed: false,
            },
        );
    }

    /// 为本地投影分配票据。
    fn new_local_ticket(
        &mut self,
        kind: TicketKind,
        pins: Vec<CoreMuxObjectRef>,
    ) -> CoreMuxTicketToken {
        let ticket = CoreMuxTicketToken(self.next_effect);
        self.next_effect = self
            .next_effect
            .checked_add(1)
            .expect("ticket token space exhausted");
        self.register_ticket(ticket, kind, pins);
        ticket
    }

    /// 结算一张票据：释放它 pin 住的引用。未知或已结算的票据是 no-op。
    fn settle_ticket(&mut self, ticket: CoreMuxTicketToken) {
        if let Some(entry) = self.tickets.remove(&ticket.get()) {
            for pin in entry.pins {
                self.release(pin);
            }
        }
    }

    /// `ActionDone` 只结算本地投影票；网络动作必须由它自己的 IO 结算输入
    /// 收尾，两者绝不结算同一张票两次。
    fn settle_projection_ticket(&mut self, ticket: CoreMuxTicketToken) {
        let projection = self.tickets.get(&ticket.get()).is_some_and(|entry| {
            matches!(
                &entry.kind,
                TicketKind::PublishGeneration { .. } | TicketKind::PublishHostEvent { .. }
            )
        });
        if projection {
            self.settle_ticket(ticket);
        }
    }

    fn settle_open_link_ticket(&mut self, attempt: CoreMuxAttemptToken) {
        let found = self
            .tickets
            .iter()
            .find(|(_, entry)| entry.kind == TicketKind::OpenLink { attempt })
            .map(|(ticket, _)| CoreMuxTicketToken(*ticket));
        if let Some(ticket) = found {
            self.settle_ticket(ticket);
        }
    }

    /// 撤销一张尚未 claim 的票据。已 claim 的票据不能撤销：carrier 已被调用，
    /// 必须等它自己的结算输入。返回是否真的撤销了。
    fn revoke_ticket(&mut self, ticket: CoreMuxTicketToken) -> bool {
        match self.tickets.get(&ticket.get()) {
            Some(entry) if !entry.claimed => {}
            _ => return false,
        }
        let entry = self
            .tickets
            .remove(&ticket.get())
            .expect("ticket presence checked above");
        for pin in entry.pins {
            self.release(pin);
        }
        true
    }

    /// 撤销所有针对该流的待执行动作票据（覆盖其 pin 的 payload）。
    fn revoke_stream_tickets(&mut self, stream: &str) {
        let stale: Vec<u64> = self
            .tickets
            .iter()
            .filter(|(_, entry)| match &entry.kind {
                TicketKind::OpenStream { stream: seen, .. }
                | TicketKind::SendItem { stream: seen, .. }
                | TicketKind::EndUplink { stream: seen, .. }
                | TicketKind::CancelStream { stream: seen, .. } => seen == stream,
                _ => false,
            })
            .map(|(ticket, _)| *ticket)
            .collect();
        for ticket in stale {
            self.revoke_ticket(CoreMuxTicketToken(ticket));
        }
    }

    /// 流终结时结算它所有剩余票据（含已 claim 的 open）：结果不会再被使用，
    /// pin 必须归还，否则已 claim 的 open 在断线后永远泄漏 payload。
    fn settle_stream_tickets(&mut self, stream: &str) {
        let stale: Vec<u64> = self
            .tickets
            .iter()
            .filter(|(_, entry)| match &entry.kind {
                TicketKind::OpenStream { stream: seen, .. }
                | TicketKind::SendItem { stream: seen, .. }
                | TicketKind::EndUplink { stream: seen, .. }
                | TicketKind::CancelStream { stream: seen, .. } => seen == stream,
                _ => false,
            })
            .map(|(ticket, _)| *ticket)
            .collect();
        for ticket in stale {
            self.settle_ticket(CoreMuxTicketToken(ticket));
        }
    }

    /// 链路消失时结算所有绑定它的票据（`retired` 的 `CloseLink` 除外：
    /// 它必须保持可 claim，socket 才关得掉）。
    fn settle_link_tickets(&mut self, link: CoreMuxLinkToken) {
        let stale: Vec<u64> = self
            .tickets
            .iter()
            .filter(|(_, entry)| match &entry.kind {
                TicketKind::StartLink { link: seen }
                | TicketKind::OpenEvents { link: seen }
                | TicketKind::OpenStream { link: seen, .. }
                | TicketKind::SendItem { link: seen, .. }
                | TicketKind::EndUplink { link: seen, .. }
                | TicketKind::CancelStream { link: seen, .. } => *seen == link,
                _ => false,
            })
            .map(|(ticket, _)| *ticket)
            .collect();
        for ticket in stale {
            self.settle_ticket(CoreMuxTicketToken(ticket));
        }
    }

    /// 撤销所有绑定该代次的本地投影票据（nested loss/close 之后旧广播必须失效）。
    fn revoke_generation_tickets(&mut self, number: u64) {
        let stale: Vec<u64> = self
            .tickets
            .iter()
            .filter(|(_, entry)| match &entry.kind {
                TicketKind::PublishGeneration { number: seen }
                | TicketKind::PublishHostEvent {
                    generation: Some(seen),
                } if *seen == number => true,
                _ => false,
            })
            .map(|(ticket, _)| *ticket)
            .collect();
        for ticket in stale {
            self.revoke_ticket(CoreMuxTicketToken(ticket));
        }
    }

    /// 关闭是终态：所有本地投影票（含没有代次的 receipt 票）都失效，pin 归还。
    fn revoke_all_projection_tickets(&mut self) {
        let stale: Vec<u64> = self
            .tickets
            .iter()
            .filter(|(_, entry)| {
                matches!(
                    &entry.kind,
                    TicketKind::PublishGeneration { .. } | TicketKind::PublishHostEvent { .. }
                )
            })
            .map(|(ticket, _)| *ticket)
            .collect();
        for ticket in stale {
            self.revoke_ticket(CoreMuxTicketToken(ticket));
        }
    }

    /// claim 时的有效性判据。`CloseLink` 是持久清理票，永远有效。
    fn ticket_valid(&self, ticket: CoreMuxTicketToken) -> bool {
        let Some(entry) = self.tickets.get(&ticket.get()) else {
            return false;
        };
        let live = self.live_link();
        match &entry.kind {
            TicketKind::OpenLink { attempt } => {
                !self.closed
                    && self
                        .pending_attempt
                        .as_ref()
                        .is_some_and(|pending| pending.attempt == *attempt)
            }
            TicketKind::StartLink { link } | TicketKind::OpenEvents { link } => {
                !self.closed && live == Some(*link)
            }
            TicketKind::CloseLink => true,
            TicketKind::OpenStream { link, stream } => {
                !self.closed
                    && live == Some(*link)
                    && self.streams.get(stream).is_some_and(|entry| {
                        entry.state == StreamState::Opening
                            && entry.open_effect.map(CoreMuxEffectToken::get) == Some(ticket.get())
                    })
            }
            TicketKind::SendItem { link, stream } => {
                !self.closed && live == Some(*link) && self.streams.contains_key(stream)
            }
            TicketKind::EndUplink { link, stream } => {
                !self.closed && live == Some(*link) && self.streams.contains_key(stream)
            }
            TicketKind::CancelStream { link, .. } => !self.closed && live == Some(*link),
            TicketKind::PublishGeneration { number } => self.is_generation_current(*number),
            TicketKind::PublishHostEvent { generation } => match generation {
                Some(number) => self.is_generation_current(*number),
                None => !self.closed,
            },
        }
    }

    /// 处理 `ClaimAction`：只 grant 一次；拒绝时撤销票据并释放 pin。
    fn on_claim(&mut self, ticket: CoreMuxTicketToken) -> bool {
        if let Some(entry) = self.tickets.get(&ticket.get()) {
            if entry.claimed {
                return false;
            }
        } else {
            return false;
        }
        if !self.ticket_valid(ticket) {
            self.revoke_ticket(ticket);
            return false;
        }
        if let Some(entry) = self.tickets.get_mut(&ticket.get()) {
            entry.claimed = true;
        }
        true
    }

    // -- 基础状态 ---------------------------------------------------------

    fn set_phase(&mut self, next: CoreMuxConnectionState, out: &mut Vec<CoreMuxAction>) {
        if self.phase == next {
            return;
        }
        self.phase = next;
        out.push(CoreMuxAction::PublishState(next));
    }

    /// 「链路活着」：Dart 的 `_isLive(link)`（`mux.dart:543`）。不要求已 ready。
    /// 发出 `CloseLink` 的每条路径都紧跟 `handle_loss`（清空 `link`），所以
    /// 这里只需判断当前是否还有链路。
    fn live_link(&self) -> Option<CoreMuxLinkToken> {
        self.link.as_ref().map(|live| live.link)
    }

    /// 取出并注销一条流，保持 `pending_opens ⊆ streams` 与
    /// `stream_order ⊆ streams` 的不变式，并释放它持有的 ref。
    ///
    /// 如果取走的是泵里那条（`Opening` 且已派发 `OpenStream`），它的 effect
    /// 结果仍会回来，但流已经不在了。此时把 effect 登记进
    /// [`orphaned_open_effects`](Self::orphaned_open_effects)，让泵继续等这一条
    /// 结算再派下一条（`mux_machine.dart:647-653`）；结果到达时只推进泵，
    /// 绝不重放该 open。
    fn take_stream(&mut self, id: &str) -> Option<StreamEntry> {
        self.pending_opens.retain(|pending| pending != id);
        self.stream_order.retain(|seen| seen != id);
        if self.open_in_flight.as_deref() == Some(id) {
            self.open_in_flight = None;
        }
        // 只有已 claim 的开工动作还可能回一个结果（carrier 真的被调用过）。
        // 未 claim 的票会被下面的撤销一并清掉，壳层跳过执行，永远不会回 outcome，
        // 因此不必留一条孤儿记录让泵等一个不存在的输入。
        let opening_effect = self
            .streams
            .get(id)
            .filter(|entry| entry.state == StreamState::Opening)
            .and_then(|entry| entry.open_effect);
        let pending_open = opening_effect.filter(|effect| {
            self.tickets
                .get(&effect.get())
                .is_some_and(|ticket| ticket.claimed)
        });
        // 流被终结后，任何还没 claim 的该流动作都变旧：撤销并释放它 pin 的 ref。
        // 已 claim 的（open 结果未知）不能撤销，但流已经没了，结果不会再被使用，
        // 同样在这里结算、把 pin 还掉，否则断线后 payload 永远泄漏。
        self.revoke_stream_tickets(id);
        self.settle_stream_tickets(id);
        let entry = self.streams.remove(id);
        if let Some(effect) = pending_open {
            self.orphaned_open_effects.insert(effect.0);
        }
        if let Some(entry) = entry.as_ref() {
            if let Some(payload) = entry.payload {
                self.release(payload);
            }
            for queued in entry.uplink.iter() {
                if let UplinkEntry::Item(value) = queued {
                    self.release(*value);
                }
            }
        }
        entry
    }

    // -- 入口 -------------------------------------------------------------

    /// 推进一步并返回有序动作。
    ///
    /// 同步、无 await；从动作执行中重入调用时按调用顺序立即处理，返回的动作
    /// 先于外层动作执行。被拒绝的调用不改变任何状态，也不产生动作。
    pub fn step(&mut self, input: CoreMuxInput) -> CoreMuxTurn {
        assert!(
            !self.disposed,
            "CoreMuxKernel::step after dispose is a caller bug"
        );
        let now = input.now_micros();
        let mut out: Vec<CoreMuxAction> = Vec::new();
        let mut rejection: Option<CoreMuxRejection> = None;
        let mut claim: Option<bool> = None;

        self.pending_release = std::mem::take(&mut self.deferred_release);

        match input {
            CoreMuxInput::ReadyRequested {
                waiter,
                timeout_micros,
                ..
            } => self.on_ready_requested(waiter, timeout_micros, now, &mut out),
            CoreMuxInput::WaiterTimedOut { waiter, .. } => {
                self.on_waiter_timed_out(waiter, &mut out);
            }
            CoreMuxInput::ReconnectRequested { .. } => self.on_reconnect(now, &mut out),
            CoreMuxInput::CloseRequested { .. } => self.on_close(&mut out),
            CoreMuxInput::OpenStreamRequested {
                stream,
                endpoint,
                payload,
                ..
            } => {
                rejection =
                    self.on_open_stream(stream, endpoint, payload, now, &mut out);
            }
            CoreMuxInput::SendItemRequested { stream, value, .. } => {
                rejection = self.on_send_item(stream, value, &mut out);
            }
            CoreMuxInput::EndUplinkRequested { stream, .. } => {
                self.on_end_uplink(stream, &mut out);
            }
            CoreMuxInput::CancelStreamRequested { stream, .. } => {
                self.on_cancel_stream(stream, &mut out);
            }
            CoreMuxInput::LinkOpened {
                attempt, link, ..
            } => self.on_link_opened(attempt, link, &mut out),
            CoreMuxInput::LinkOpenFailed {
                attempt, failure, ..
            } => self.on_link_open_failed(attempt, failure, now, &mut out),
            CoreMuxInput::LinkStarted {
                link,
                events_stream,
                ..
            } => self.on_link_started(link, events_stream, now, &mut out),
            CoreMuxInput::FrameReceived {
                link,
                stream,
                frame,
                ..
            } => self.on_frame_received(link, stream, frame, now, &mut out),
            CoreMuxInput::LinkLost { link, failure, .. } => {
                self.on_link_lost(link, failure, now, &mut out);
            }
            CoreMuxInput::TimerFired { timer, .. } => {
                self.on_timer_fired(timer, now, &mut out);
            }
            CoreMuxInput::JitterSampled {
                jitter, sample, ..
            } => self.on_jitter_sampled(jitter, sample, now, &mut out),
            CoreMuxInput::IoOutcome {
                effect,
                status,
                failure,
                ..
            } => self.on_io_outcome(effect, status, failure, now, &mut out),
            CoreMuxInput::ResolvePendingRequest {
                request_id,
                cancelled_event,
                ..
            } => self.on_resolve_pending_request(request_id, cancelled_event, &mut out),
            CoreMuxInput::ClaimAction { ticket, .. } => {
                claim = Some(self.on_claim(ticket));
            }
            CoreMuxInput::ActionDone { ticket, .. } => self.settle_projection_ticket(ticket),
        }

        if rejection.is_some() {
            // 合同 assert：被拒绝的调用不能产生动作。拒绝路径只允许改
            // deferred_release，不允许改内核可见状态。待释放的 ref 也只能
            // 顺延，不能在拒绝 turn 里发 `ReleaseObjects`。
            debug_assert!(out.is_empty(), "rejected step must not emit actions");
            out.clear();
            self.deferred_release.append(&mut self.pending_release);
        } else if !self.pending_release.is_empty() {
            let refs = std::mem::take(&mut self.pending_release);
            out.push(CoreMuxAction::ReleaseObjects(refs));
        }

        match rejection {
            Some(rejection) => CoreMuxTurn::rejected(rejection),
            None => CoreMuxTurn::claimed_opt(claim, out),
        }
    }

    // -- waiter -----------------------------------------------------------

    fn on_ready_requested(
        &mut self,
        waiter: CoreMuxWaiterId,
        timeout_micros: Option<u64>,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        if self.closed {
            out.push(CoreMuxAction::FailWaiter {
                waiter,
                error: error_closed(),
            });
            return;
        }
        if let Some(generation) = self.current_generation.as_ref() {
            out.push(CoreMuxAction::CompleteWaiter {
                waiter,
                generation: generation.clone(),
            });
            return;
        }
        if self.phase == CoreMuxConnectionState::Unauthorized {
            // 拒绝终态：需要用户动作，`ready()` 立刻失败而不是排进等待集，
            // 否则 `running` 会被重新置真并触发一次不该发生的重连。
            let error = self
                .last_error
                .clone()
                .unwrap_or_else(|| error_protocol("mux is unauthorized"));
            out.push(CoreMuxAction::FailWaiter { waiter, error });
            return;
        }

        self.waiters.push(WaiterEntry {
            id: waiter,
            timer: None,
            timeout_micros: timeout_micros.unwrap_or(0),
        });
        self.running = true;
        self.ensure_connecting(now, out);

        if let Some(timeout) = timeout_micros {
            let timer = self.new_timer();
            if let Some(entry) = self.waiters.last_mut() {
                entry.timer = Some(timer);
            }
            out.push(CoreMuxAction::ArmTimer {
                timer,
                deadline_micros: deadline(now, timeout),
                purpose: CoreMuxTimerPurpose::WaiterTimeout,
            });
        }
    }

    fn on_waiter_timed_out(
        &mut self,
        waiter: CoreMuxWaiterId,
        out: &mut Vec<CoreMuxAction>,
    ) {
        let Some(position) = self.waiters.iter().position(|entry| entry.id == waiter) else {
            return;
        };
        let entry = self.waiters.remove(position);
        if let Some(timer) = entry.timer {
            out.push(CoreMuxAction::CancelTimer(timer));
        }
        out.push(CoreMuxAction::FailWaiter {
            waiter,
            error: error_transport(format!(
                "no ready Host generation within {}µs",
                entry.timeout_micros
            )),
        });
    }

    // -- 连接生命周期 -----------------------------------------------------

    fn on_reconnect(&mut self, now: u64, out: &mut Vec<CoreMuxAction>) {
        if self.closed {
            return;
        }
        self.running = true;
        // Unauthorized 是唯一需要用户动作的死锁态：只有显式重连能解锁
        // （`mux.dart:392-397` 的 `_refuse` 语义）。这里静默清掉它，让后面的
        // `ensure_connecting` 能真正发起新连接；不单独广播，状态由
        // `ensure_connecting` 按 `ever_connected` 统一发布。
        if self.phase == CoreMuxConnectionState::Unauthorized {
            self.phase = CoreMuxConnectionState::Idle;
        }

        if let Some(link) = self.live_link() {
            let effect = self.new_effect();
            self.register_ticket(
                CoreMuxTicketToken(effect.get()),
                TicketKind::CloseLink,
                Vec::new(),
            );
            // 先关链路再清理：`CloseLink` 携带的 link token 此刻仍有效。
            out.push(CoreMuxAction::CloseLink {
                link,
                effect,
                code: 4000,
                reason: "reconnect requested".to_owned(),
            });
            let loss = error_carrier_lost("reconnect requested");
            // 只清理，不排退避：显式重连要立刻连，不能等一个 backoff。
            self.cleanup_loss(&loss, out);
        }

        self.retry_index = 0;
        if self.pending_attempt.is_none() {
            if let Some(timer) = self.retry_timer.take() {
                out.push(CoreMuxAction::CancelTimer(timer));
            }
            // 还没 arm 的抽样也要作废，否则迟到的 `JitterSampled` 会再武装
            // 一个刚被显式重连取代的退避。
            self.pending_jitter = None;
        }
        self.ensure_connecting(now, out);
    }

    fn on_close(&mut self, out: &mut Vec<CoreMuxAction>) {
        if self.closed {
            return;
        }
        self.closed = true;
        self.running = false;

        if let Some(timer) = self.retry_timer.take() {
            out.push(CoreMuxAction::CancelTimer(timer));
        }
        if let Some(timer) = self.ready_timer.take() {
            out.push(CoreMuxAction::CancelTimer(timer));
        }
        self.pending_jitter = None;

        let error = error_closed();

        // 已派发流按 open 插入序失败，再失败排队中的 open
        // （`mux.dart:301-305` 的顺序）。
        for id in std::mem::take(&mut self.stream_order) {
            if self.take_stream(&id).is_some() {
                out.push(CoreMuxAction::FailStream {
                    stream: CoreMuxStreamId(id),
                    error: error.clone(),
                });
            }
        }
        for id in std::mem::take(&mut self.pending_opens) {
            if self.take_stream(&id).is_some() {
                out.push(CoreMuxAction::FailStream {
                    stream: CoreMuxStreamId(id),
                    error: error.clone(),
                });
            }
        }
        self.open_in_flight = None;

        for entry in std::mem::take(&mut self.waiters) {
            if let Some(timer) = entry.timer {
                out.push(CoreMuxAction::CancelTimer(timer));
            }
            out.push(CoreMuxAction::FailWaiter {
                waiter: entry.id,
                error: error.clone(),
            });
        }

        if let Some(generation) = self.current_generation.take() {
            self.revoke_generation_tickets(generation.number);
            out.push(CoreMuxAction::RevokeGeneration(generation.number));
        }
        // 没有代次归属的本地 receipt（`ResolvePendingRequest`）也一样失效。
        self.revoke_all_projection_tickets();

        // 关闭是终态：链路上所有未结算的动作票都失去意义，pin 必须归还。
        // 必须在注册这张 `CloseLink` 票之前做，且 `CloseLink` 本身不在
        // `settle_link_tickets` 的集合里，所以它仍保持可 claim。
        if let Some(link) = self.live_link() {
            self.settle_link_tickets(link);
        }
        if let Some(pending) = self.pending_attempt.as_ref() {
            let attempt = pending.attempt;
            self.settle_open_link_ticket(attempt);
        }

        let link = self.link.take().map(|live| live.link);
        self.pending_attempt = None;
        self.pending_requests.clear();

        if let Some(link) = link {
            let effect = self.new_effect();
            self.register_ticket(
                CoreMuxTicketToken(effect.get()),
                TicketKind::CloseLink,
                Vec::new(),
            );
            out.push(CoreMuxAction::CloseLink {
                link,
                effect,
                code: 1000,
                reason: "client closed".to_owned(),
            });
        }

        self.set_phase(CoreMuxConnectionState::Closed, out);
    }

    // -- 逻辑流 -----------------------------------------------------------

    fn on_open_stream(
        &mut self,
        stream: CoreMuxStreamId,
        endpoint: String,
        payload: CoreMuxObjectRef,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) -> Option<CoreMuxRejection> {
        if self.closed {
            self.defer_release(payload);
            return Some(CoreMuxRejection::MuxClosed);
        }
        self.own(payload);
        let id = stream.0;
        self.streams.insert(
            id.clone(),
            StreamEntry {
                state: StreamState::Queued,
                endpoint,
                payload: Some(payload),
                uplink: VecDeque::new(),
                open_effect: None,
            },
        );
        self.pending_opens.push(id);

        if self.phase == CoreMuxConnectionState::Connected && self.live_link().is_some() {
            self.pump_open(out);
        } else if self.phase == CoreMuxConnectionState::Unauthorized {
            // Unauthorized 只有显式 `ReconnectRequested` 才解锁新连接
            // （`mux.dart:392-397` 的 `_refuse` 语义）。这里只保留请求排队，
            // 绝不自己发起连接，否则 401/403 会被 open 无限重试穿透。
            self.running = false;
        } else {
            self.running = true;
            self.ensure_connecting(now, out);
        }
        None
    }

    fn on_send_item(
        &mut self,
        stream: CoreMuxStreamId,
        value: CoreMuxObjectRef,
        out: &mut Vec<CoreMuxAction>,
    ) -> Option<CoreMuxRejection> {
        // 与 `MuxStream.send`（`mux.dart:578-585`）同序：先能力，后关闭态。
        if !self.config.supports_uplink {
            self.defer_release(value);
            return Some(CoreMuxRejection::UnsupportedUplink);
        }
        if !self.streams.contains_key(&stream.0) {
            self.defer_release(value);
            return Some(CoreMuxRejection::StreamClosed);
        }
        self.own(value);
        if let Some(entry) = self.streams.get_mut(&stream.0) {
            entry.uplink.push_back(UplinkEntry::Item(value));
        }
        self.flush_uplink(&stream.0, out);
        None
    }

    fn on_end_uplink(
        &mut self,
        stream: CoreMuxStreamId,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 无 uplink 能力或流已终结都是 no-op（`mux.dart:588-592`）。
        if !self.config.supports_uplink {
            return;
        }
        let Some(entry) = self.streams.get_mut(&stream.0) else {
            return;
        };
        entry.uplink.push_back(UplinkEntry::End);
        self.flush_uplink(&stream.0, out);
    }

    fn on_cancel_stream(
        &mut self,
        stream: CoreMuxStreamId,
        out: &mut Vec<CoreMuxAction>,
    ) {
        let id = stream.0.clone();
        if !self.streams.contains_key(&id) {
            return;
        }

        // 只有已派发、链路仍活、并且确实在 wire 上发生过的 open 才欠一次
        // cancel（`mux.dart:595-607`）：
        // - `Opened`：open 已经成功返回，流必然存在于对端 → 必须发 cancel；
        // - `Opening`：只有那次 open 已经 claim（carrier 被调用、结果未知）才
        //   可能欠一次 wire cancel；还没 claim 的 open 在 wire 上什么都没发生。
        //
        // 必须在 `take_stream` 之前判定：它会撤销/结算该流的票据。
        let (state, open_effect) = self
            .streams
            .get(&id)
            .map(|entry| (entry.state, entry.open_effect))
            .expect("presence checked above");
        let on_wire = match state {
            StreamState::Opening => open_effect
                .map(|effect| self.tickets.get(&effect.get()).is_some_and(|t| t.claimed))
                .unwrap_or(false),
            StreamState::Opened => true,
            StreamState::Queued => false,
        };

        let Some(_entry) = self.take_stream(&id) else {
            return;
        };
        if on_wire {
            if let Some(link) = self.live_link() {
                let effect = self.new_effect();
                self.register_ticket(
                    CoreMuxTicketToken(effect.get()),
                    TicketKind::CancelStream {
                        link,
                        stream: id.clone(),
                    },
                    Vec::new(),
                );
                self.wire_effects
                    .insert(effect.0, CoreMuxStreamId(id.clone()));
                out.push(CoreMuxAction::CancelStream {
                    link,
                    stream: stream.clone(),
                    effect,
                });
            }
        }
        out.push(CoreMuxAction::FinishStream(stream));

        // 取消的可能正是泵里那条流，它的 `IoOutcome` 已不会再推进队列；
        // `pump_open` 自身幂等（有 in-flight 或非 Connected 就早退）。
        self.pump_open(out);
    }

    /// 串行 open 泵：一次只派发一条，等它的 `IoOutcome` 结算后再派下一条
    /// （`mux_machine.dart:647-653`）。
    fn pump_open(&mut self, out: &mut Vec<CoreMuxAction>) {
        if self.open_in_flight.is_some() {
            return;
        }
        if self.phase != CoreMuxConnectionState::Connected {
            return;
        }
        let Some(link) = self.live_link() else {
            return;
        };

        loop {
            let Some(id) = self.pending_opens.first().cloned() else {
                return;
            };
            let ready = match self.streams.get(&id) {
                Some(entry) if entry.state == StreamState::Queued => {
                    entry.payload.map(|payload| (entry.endpoint.clone(), payload))
                }
                _ => None,
            };
            self.pending_opens.remove(0);
            let Some((endpoint, payload)) = ready else {
                continue;
            };

            if let Some(entry) = self.streams.get_mut(&id) {
                entry.state = StreamState::Opening;
            }
            self.stream_order.push(id.clone());
            self.open_in_flight = Some(id.clone());

            let effect = self.new_effect();
            if let Some(entry) = self.streams.get_mut(&id) {
                entry.open_effect = Some(effect);
            }
            // 票据 pin 住 payload：open 被撤销/结算前 ref 不能回收，即使外层
            // 已经因为同步重入把这条流从表里删掉。
            self.register_ticket(
                CoreMuxTicketToken(effect.get()),
                TicketKind::OpenStream {
                    link,
                    stream: id.clone(),
                },
                vec![payload],
            );
            out.push(CoreMuxAction::OpenStream {
                link,
                stream: CoreMuxStreamId(id),
                endpoint,
                payload,
                effect,
            });
            return;
        }
    }

    /// 冲掉一条已打开流的上行队列（`mux.dart:609-621`）。
    fn flush_uplink(&mut self, id: &str, out: &mut Vec<CoreMuxAction>) {
        let Some(link) = self.live_link() else {
            return;
        };
        let queued = match self.streams.get_mut(id) {
            Some(entry) if entry.state == StreamState::Opened => std::mem::take(&mut entry.uplink),
            _ => return,
        };
        for queued in queued {
            match queued {
                UplinkEntry::Item(value) => {
                    let effect = self.new_effect();
                    // 上行 effect 的结果会回来（`mux_machine.dart:513-523`）；
                    // 记下它属于哪条流，失败时才能定向终结该流。
                    self.wire_effects
                        .insert(effect.0, CoreMuxStreamId(id.to_owned()));
                    self.register_ticket(
                        CoreMuxTicketToken(effect.get()),
                        TicketKind::SendItem {
                            link,
                            stream: id.to_owned(),
                        },
                        vec![value],
                    );
                    out.push(CoreMuxAction::SendItem {
                        link,
                        stream: CoreMuxStreamId(id.to_owned()),
                        value,
                        effect,
                    });
                    // 业务所有权交给 carrier；票据 pin 保留到结算。
                    self.release(value);
                }
                UplinkEntry::End => {
                    let effect = self.new_effect();
                    self.wire_effects
                        .insert(effect.0, CoreMuxStreamId(id.to_owned()));
                    self.register_ticket(
                        CoreMuxTicketToken(effect.get()),
                        TicketKind::EndUplink {
                            link,
                            stream: id.to_owned(),
                        },
                        Vec::new(),
                    );
                    out.push(CoreMuxAction::EndUplink {
                        link,
                        stream: CoreMuxStreamId(id.to_owned()),
                        effect,
                    });
                }
            }
        }
    }

    // -- 链路生命周期 -----------------------------------------------------

    fn on_link_opened(
        &mut self,
        attempt: CoreMuxAttemptToken,
        link: CoreMuxLinkToken,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 不是当前等待的那次尝试：旧链路不能复活，但物理 link 已经建立，
        // 必须显式关闭，否则泄漏一条没人持有的连接（`mux_machine.dart:635-645`）。
        self.settle_open_link_ticket(attempt);
        let current = self
            .pending_attempt
            .as_ref()
            .is_some_and(|pending| pending.attempt == attempt);
        if !current {
            let effect = self.new_effect();
            self.register_ticket(
                CoreMuxTicketToken(effect.get()),
                TicketKind::CloseLink,
                Vec::new(),
            );
            out.push(CoreMuxAction::CloseLink {
                link,
                effect,
                code: 1000,
                reason: "stale attempt".to_owned(),
            });
            return;
        }
        self.pending_attempt = None;

        let effect = self.new_effect();
        self.register_ticket(
            CoreMuxTicketToken(effect.get()),
            TicketKind::StartLink { link },
            Vec::new(),
        );
        self.link = Some(LiveLink {
            link,
            started: false,
            start_effect: Some(effect),
            events_stream: None,
            events_open_effect: None,
        });
        out.push(CoreMuxAction::StartLink { link, effect });
    }

    fn on_link_open_failed(
        &mut self,
        attempt: CoreMuxAttemptToken,
        failure: CoreMuxError,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 不是当前等待的那次尝试：输入把 failure 的 ref 交给了内核，必须在这里
        // 结算掉（先登记所有权再释放），否则壳层的 ref 永远不会回收
        // （`mux_machine.dart:349-356`）。
        self.settle_open_link_ticket(attempt);
        let current = self
            .pending_attempt
            .as_ref()
            .is_some_and(|pending| pending.attempt == attempt);
        if !current {
            self.own_error(&failure);
            self.release_error(&failure);
            return;
        }
        self.pending_attempt = None;

        self.set_last_error(failure.clone());
        if failure.is_unauthorized() {
            // `_refuse`（`mux.dart:392-397`）：需要用户动作，停止重连。
            self.running = false;
            self.set_phase(CoreMuxConnectionState::Unauthorized, out);
            self.fail_waiters(&failure, out);
        } else {
            self.schedule_retry(now, out);
        }
        // 引用已由 `set_last_error` 接管，壳层可继续通过 `last_error` 解析；
        // 这里不能再释放，否则 `last_error` 会持有已释放的 ref。
    }

    fn on_link_started(
        &mut self,
        link: CoreMuxLinkToken,
        events_stream: CoreMuxStreamId,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        let Some(live) = self.link.as_ref() else {
            return;
        };
        if live.link != link || live.started {
            return;
        }

        let effect = self.new_effect();
        let timer = self.new_timer();
        // `start` 以 `LinkStarted` 结算而不是 `IoOutcome`
        // （`mux_machine.dart:612-622`），到这里它的 effect 已经完成。
        let start_effect = self.link.as_ref().and_then(|live| live.start_effect);
        if let Some(start_effect) = start_effect {
            self.settle_ticket(CoreMuxTicketToken(start_effect.get()));
        }
        self.register_ticket(
            CoreMuxTicketToken(effect.get()),
            TicketKind::OpenEvents { link },
            Vec::new(),
        );
        if let Some(live) = self.link.as_mut() {
            live.started = true;
            live.start_effect = None;
            live.events_stream = Some(events_stream.clone());
            live.events_open_effect = Some(effect);
        }
        out.push(CoreMuxAction::OpenEvents {
            link,
            stream: events_stream,
            effect,
        });

        self.ready_timer = Some(timer);
        out.push(CoreMuxAction::ArmTimer {
            timer,
            deadline_micros: deadline(now, self.config.ready_timeout_micros),
            purpose: CoreMuxTimerPurpose::ReadyTimeout,
        });
    }

    fn on_frame_received(
        &mut self,
        link: CoreMuxLinkToken,
        stream: CoreMuxStreamId,
        frame: CoreMuxFrame,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 旧链路 / 关闭后的帧：忽略并释放引用对象（`mux_machine.dart:471-484`）。
        let live = self.link.as_ref().is_some_and(|live| live.link == link);
        if self.closed || !live {
            self.own_frame(&frame);
            self.release_frame(&frame);
            return;
        }

        let is_events = self
            .link
            .as_ref()
            .and_then(|live| live.events_stream.as_ref())
            .is_some_and(|events| events == &stream);

        if is_events {
            match frame {
                CoreMuxFrame::Host(event) => {
                    self.own(event.event_ref);
                    self.handle_host_frame(event, now, out);
                }
                other => self.handle_events_failure(other, now, out),
            }
            return;
        }

        self.own_frame(&frame);
        if !self.streams.contains_key(&stream.0) {
            self.release_frame(&frame);
            return;
        }
        // Queued / Opening / Opened 都允许收下行帧（`mux_machine.dart:647-653`）。

        match frame {
            CoreMuxFrame::Item(value) => {
                out.push(CoreMuxAction::DeliverItem {
                    stream: stream.clone(),
                    value,
                });
                if let CoreMuxPayload::Ref(value) = value {
                    self.release(value);
                }
            }
            CoreMuxFrame::End => {
                self.take_stream(&stream.0);
                out.push(CoreMuxAction::FinishStream(stream));
                // 提前终结的那条 open 若正占着泵，effect 结果还会回来；
                // 先推进泵是安全的（`orphaned_open_effects` + `open_in_flight`
                // 保证它绝不会被重放），否则后续 open 会一直卡到 loss。
                self.pump_open(out);
            }
            CoreMuxFrame::Error(error) => {
                self.take_stream(&stream.0);
                out.push(CoreMuxAction::FailStream {
                    stream,
                    error: error.clone(),
                });
                self.release_error(&error);
                self.pump_open(out);
            }
            CoreMuxFrame::Host(event) => {
                // 不是当前 `$events` 流上的 host 帧：只释放。帧已通过
                // `own_frame` 登记过所有权，未登记时 `release` 是静默 no-op。
                self.release(event.event_ref);
            }
        }
    }

    /// `$events` 上的非 `item` 帧（`mux.dart:411-425`）。
    fn handle_events_failure(
        &mut self,
        frame: CoreMuxFrame,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 帧是新输入、ref 的所有权已移交内核：任何丢弃分支都必须先登记再释放，
        // 否则壳层交出的对象永远不会回收（`mux_machine.dart:349-356`）。
        let Some(link) = self.link.as_ref().map(|live| live.link) else {
            self.own_frame(&frame);
            self.release_frame(&frame);
            return;
        };

        // 先按借用判断帧种类，再按值取出错误；避免 match 移动后仍借用 frame。
        match &frame {
            CoreMuxFrame::Error(_) | CoreMuxFrame::End => {}
            CoreMuxFrame::Item(_) | CoreMuxFrame::Host(_) => {
                self.own_frame(&frame);
                self.release_frame(&frame);
                return;
            }
        }
        self.own_frame(&frame);
        let failure = match frame {
            CoreMuxFrame::Error(error) => error,
            _ => error_carrier_lost("$events ended"),
        };

        self.set_last_error(failure);
        let previous = self
            .last_error
            .as_ref()
            .map(|error| error.message.clone())
            .unwrap_or_default();
        let loss = error_carrier_lost(format!("$events stream closed: {}", previous));
        let effect = self.new_effect();
        self.register_ticket(
            CoreMuxTicketToken(effect.get()),
            TicketKind::CloseLink,
            Vec::new(),
        );
        out.push(CoreMuxAction::CloseLink {
            link,
            effect,
            code: 4003,
            reason: "$events closed".to_owned(),
        });
        self.handle_loss(loss, now, out);
    }

    fn on_link_lost(
        &mut self,
        link: CoreMuxLinkToken,
        failure: CoreMuxError,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 丢弃分支的 ref 同样是壳层交过来的，必须登记后释放。
        if self.closed {
            self.own_error(&failure);
            self.release_error(&failure);
            return;
        }
        let live = self.link.as_ref().is_some_and(|live| live.link == link);
        if !live {
            // 已替换的旧链路：它的 loss 不得影响新链路。
            self.own_error(&failure);
            self.release_error(&failure);
            return;
        }
        // 每个有效 loss 都要留下投影：`last_error` 是壳层与用户看得到的唯一
        // 失败原因（`mux.dart:328-330`），不能只走内部 `handle_loss`。
        // `set_last_error` 会接管 ref 的所有权并保留到被下一次错误替换，
        // 因此这里不能再释放：本 turn 的 `FailStream` 仍需要这些 ref 可解析。
        self.set_last_error(failure.clone());
        self.handle_loss(failure, now, out);
    }

    fn on_timer_fired(
        &mut self,
        timer: CoreMuxTimerToken,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        if self.ready_timer == Some(timer) {
            self.ready_timer = None;
            if self.current_generation.is_some() {
                return;
            }
            let Some(link) = self.live_link() else {
                return;
            };
            self.set_last_error(error_transport(
                "Host did not send ready on $events in time",
            ));
            let effect = self.new_effect();
            self.register_ticket(
                CoreMuxTicketToken(effect.get()),
                TicketKind::CloseLink,
                Vec::new(),
            );
            out.push(CoreMuxAction::CloseLink {
                link,
                effect,
                code: 4001,
                reason: "ready timeout".to_owned(),
            });
            self.handle_loss(error_carrier_lost("ready timeout"), now, out);
            return;
        }

        if self.retry_timer == Some(timer) {
            self.retry_timer = None;
            self.ensure_connecting(now, out);
            return;
        }

        let Some(position) = self
            .waiters
            .iter()
            .position(|entry| entry.timer == Some(timer))
        else {
            return;
        };
        let entry = self.waiters.remove(position);
        // 与 `WaiterTimedOut` 路径一致：fired 的 timer 同样要从壳层登记里释放
        // （`mux_machine.dart:744-749` 的 CancelTimer 覆盖 fired）。位置是按
        // token 匹配出来的，所以只取消这一个 waiter 的登记，其他 waiter 不受影响。
        out.push(CoreMuxAction::CancelTimer(timer));
        out.push(CoreMuxAction::FailWaiter {
            waiter: entry.id,
            error: error_transport(format!(
                "no ready Host generation within {}µs",
                entry.timeout_micros
            )),
        });
    }

    fn on_jitter_sampled(
        &mut self,
        jitter: CoreMuxJitterToken,
        sample: f64,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        let Some(pending) = self.pending_jitter else {
            return;
        };
        if pending.jitter != jitter {
            return;
        }
        self.pending_jitter = None;

        // Dart `cap * (0.5 + random.nextDouble() * 0.5)` + Duration 乘法取整
        // （`mux.dart:504`）。
        let normalized = if sample.is_nan() {
            0.0
        } else if sample < 0.0 {
            0.0
        } else if sample >= 1.0 {
            0.999_999_999_999_999_9
        } else {
            sample
        };
        let delay = scale_micros(pending.cap_micros, 0.5 + normalized * 0.5);

        let timer = self.new_timer();
        self.retry_timer = Some(timer);
        out.push(CoreMuxAction::ArmTimer {
            timer,
            deadline_micros: deadline(now, delay),
            purpose: CoreMuxTimerPurpose::RetryBackoff,
        });
    }

    fn on_io_outcome(
        &mut self,
        effect: CoreMuxEffectToken,
        status: CoreMuxIoStatus,
        failure: Option<CoreMuxError>,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 0. 结果到达即结算该 effect 的票据（释放它 pin 的 ref）。被撤销/已结算
        //    的票据是 no-op；`ActionDone` 走同一结算点，因此不会重复扣减。
        self.settle_ticket(CoreMuxTicketToken(effect.get()));

        // 1. `$events` 的 open 结果。Dart 里 `link.open` 是同步 void，没有这个
        //    分支；失败按「`$events` 打不开」处理，与 4003 路径一致。
        let events_effect = self
            .link
            .as_ref()
            .and_then(|live| live.events_open_effect);
        if events_effect == Some(effect) {
            if let Some(live) = self.link.as_mut() {
                live.events_open_effect = None;
            }
            if status == CoreMuxIoStatus::Ok {
                self.release_optional_error(&failure);
                return;
            }
            let error = failure.unwrap_or_else(|| error_carrier_lost("$events closed"));
            let previous = error.message.clone();
            self.set_last_error(error);
            let loss = error_carrier_lost(format!("$events stream closed: {}", previous));
            if let Some(link) = self.live_link() {
                let close = self.new_effect();
                self.register_ticket(
                    CoreMuxTicketToken(close.get()),
                    TicketKind::CloseLink,
                    Vec::new(),
                );
                out.push(CoreMuxAction::CloseLink {
                    link,
                    effect: close,
                    code: 4003,
                    reason: "$events closed".to_owned(),
                });
            }
            self.handle_loss(loss, now, out);
            return;
        }

        // 2. 当前链路的 close 结果：loss 已经清过状态，无需再做什么。
        //    `CloseLink` 的票据在这里结算（未知票据是 no-op）。

        // 2b. `StartLink` 的结果。合同里 `link.start` 以 `LinkStarted` 结算
        //     （`mux_machine.dart:612-622`），但桥接层仍可能把它报成失败：这时
        //     链路起不来，必须退出当前链路并让 waiter 收到终止，而不是静默
        //     掉进「未知 effect」。
        let start_effect = self.link.as_ref().and_then(|live| live.start_effect);
        if start_effect == Some(effect) {
            if let Some(live) = self.link.as_mut() {
                live.start_effect = None;
            }
            if status == CoreMuxIoStatus::Ok {
                self.release_optional_error(&failure);
                return;
            }
            let error = failure.unwrap_or_else(|| error_carrier_lost("link start failed"));
            let previous = error.message.clone();
            self.set_last_error(error);
            self.handle_loss(
                error_carrier_lost(format!("link start failed: {}", previous)),
                now,
                out,
            );
            return;
        }

        // 2c. 已派发的上行 effect（`SendItem` / `EndUplink` / `CancelStream`）。
        //     失败必须让所属流收到自己的错误（`mux_machine.dart:513-523`），
        //     并释放它的 ref；成功只清账。
        if let Some(stream) = self.wire_effects.remove(&effect.0) {
            if status == CoreMuxIoStatus::Ok {
                self.release_optional_error(&failure);
                return;
            }
            let error = failure.unwrap_or_else(|| error_carrier_lost("uplink failed"));
            let finish = self.take_stream(&stream.0);
            if finish.is_some() {
                out.push(CoreMuxAction::FailStream {
                    stream,
                    error: error.clone(),
                });
            }
            // 失败对象是输入携带的：先登记所有权再释放。
            self.own_error(&error);
            self.release_error(&error);
            self.pump_open(out);
            return;
        }

        // 3. 逻辑流的 open 结果。
        let target = self
            .streams
            .iter()
            .find(|(_, entry)| entry.open_effect == Some(effect))
            .map(|(id, _)| id.clone());
        let Some(id) = target else {
            // 流已经先行终结（取消 / 下行 `End`/`Error` / loss）：它的 open
            // 结果仍会回来，泵必须等这次结算才能派下一条，但绝不重放
            // （`mux_machine.dart:647-653`）。`take_stream` 已把它登记为孤儿。
            if self.orphaned_open_effects.remove(&effect.0) {
                self.release_optional_error(&failure);
                self.pump_open(out);
                return;
            }
            self.release_optional_error(&failure);
            return;
        };

        match status {
            CoreMuxIoStatus::Ok => {
                let payload = match self.streams.get_mut(&id) {
                    Some(entry) => {
                        entry.state = StreamState::Opened;
                        entry.open_effect = None;
                        entry.payload.take()
                    }
                    None => None,
                };
                if let Some(payload) = payload {
                    self.release(payload);
                }
                if self.open_in_flight.as_deref() == Some(id.as_str()) {
                    self.open_in_flight = None;
                }
                // 先派下一条 open，再冲本条的上行：动作是同步执行的
                // （`mux_machine.dart:541-554`），执行 `SendItem(a)` 时可能
                // 重入取消刚排队的 b。先把 b 派发出去，重入就只会得到合法的
                // `CancelStream(b)`；反过来先发上行，取消方拿到的 b 还是
                // `Queued`，外层随后仍会补一条带失效中间态的 `OpenStream(b)`。
                self.pump_open(out);
                self.flush_uplink(&id, out);
            }
            CoreMuxIoStatus::Failed => {
                // 已派发但结果失败：本地终结，绝不重放。
                let error = failure.unwrap_or_else(|| error_carrier_lost("open failed"));
                let finish = self.take_stream(&id);
                if finish.is_some() {
                    out.push(CoreMuxAction::FailStream {
                        stream: CoreMuxStreamId(id),
                        error: error.clone(),
                    });
                }
                // 失败对象是输入携带的：先登记所有权再释放。
                self.own_error(&error);
                self.release_error(&error);
                self.pump_open(out);
            }
        }
    }

    fn on_resolve_pending_request(
        &mut self,
        request_id: CoreMuxRequestId,
        cancelled_event: CoreMuxObjectRef,
        out: &mut Vec<CoreMuxAction>,
    ) {
        if self.closed {
            // 关闭后不发布，直接释放（`mux_machine.dart:525-535`）。
            self.own(cancelled_event);
            self.release(cancelled_event);
            return;
        }
        self.own(cancelled_event);
        self.pending_requests.retain(|pending| pending != &request_id.0);
        // 无条件发布，即使该 id 从未 pending（`mux.dart:289-292`）。
        // 这是本地 receipt，不隶属任何代次，因此不带 provenance。
        let ticket =
            self.new_local_ticket(TicketKind::PublishHostEvent { generation: None }, vec![cancelled_event]);
        out.push(CoreMuxAction::PublishHostEvent {
            event: cancelled_event,
            generation: None,
            ticket,
        });
        // 交给票据 pin 独占；`ActionDone` 或关闭撤销后才释放。
        self.release(cancelled_event);
    }

    // -- `$events` -------------------------------------------------------

    fn handle_host_frame(
        &mut self,
        event: CoreMuxHostEvent,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        // 首项 ready：成立一代（`mux.dart:428-450`）。
        if event.kind == CoreMuxHostEventKind::Ready && self.current_generation.is_none() {
            let Some(ready) = event.ready else {
                // 合同保证 ready 必带信息；防御不到就按协议失败处理。
                self.set_last_error(error_protocol("$events ready without metadata"));
                self.release(event.event_ref);
                return;
            };
            self.accept_first_ready(event.event_ref, ready, now, out);
            return;
        }

        // 首项不是 ready：`$events` 上第一条 host 事件必须是 ready
        // （`mux.dart:424-431`）。协议失败：关闭链路、不广播该事件。
        if self.current_generation.is_none() {
            self.set_last_error(error_protocol("$events sent a host event before ready"));
            self.release(event.event_ref);
            let loss = error_carrier_lost("$events protocol failure before ready");
            if let Some(link) = self.live_link() {
                let effect = self.new_effect();
                self.register_ticket(
                    CoreMuxTicketToken(effect.get()),
                    TicketKind::CloseLink,
                    Vec::new(),
                );
                out.push(CoreMuxAction::CloseLink {
                    link,
                    effect,
                    code: 4002,
                    reason: "protocol failure".to_owned(),
                });
            }
            self.handle_loss(loss, now, out);
            return;
        }

        // 已成立代次后，重复 ready 只是普通 host event。
        match event.kind {
            CoreMuxHostEventKind::Ready => {}
            CoreMuxHostEventKind::ApprovalRequest
            | CoreMuxHostEventKind::UserQuestionRequest
            | CoreMuxHostEventKind::PendingUnknown => {
                if let Some(request_id) = event.request_id.as_ref() {
                    self.push_pending_request(request_id);
                }
            }
            CoreMuxHostEventKind::RequestCancelled => {
                if let Some(request_id) = event.request_id.as_ref() {
                    self.pending_requests.retain(|pending| pending != &request_id.0);
                }
            }
            CoreMuxHostEventKind::Other => {}
        }

        let generation = self.current_generation.as_ref().map(|ready| ready.number);
        // receipt 的 ref 由票据 pin 住，直到壳层执行完这条投影再结算。
        let ticket = self.new_local_ticket(
            TicketKind::PublishHostEvent { generation },
            vec![event.event_ref],
        );
        out.push(CoreMuxAction::PublishHostEvent {
            event: event.event_ref,
            generation,
            ticket,
        });
        // 交给票据 pin 独占；执行完成或代次失效后才释放。
        self.release(event.event_ref);
    }

    /// 首 ready 的严格动作次序（`mux.dart:433-449`）。
    fn accept_first_ready(
        &mut self,
        event_ref: CoreMuxObjectRef,
        ready: CoreMuxReadyInfo,
        _now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        if let Some(timer) = self.ready_timer.take() {
            out.push(CoreMuxAction::CancelTimer(timer));
        }
        self.retry_index = 0;
        self.ever_connected = true;
        self.pending_requests.clear();

        self.last_generation_number = self
            .last_generation_number
            .checked_add(1)
            .expect("generation space exhausted");
        let generation = CoreMuxGenerationInfo {
            number: self.last_generation_number,
            client_id: ready.client_id,
            home: ready.home,
        };
        self.current_generation = Some(generation.clone());

        out.push(CoreMuxAction::CommitGeneration(generation.clone()));
        self.set_phase(CoreMuxConnectionState::Connected, out);

        for entry in std::mem::take(&mut self.waiters) {
            if let Some(timer) = entry.timer {
                out.push(CoreMuxAction::CancelTimer(timer));
            }
            out.push(CoreMuxAction::CompleteWaiter {
                waiter: entry.id,
                generation: generation.clone(),
            });
        }

        self.pump_open(out);

        // 泵里的 `OpenStream(a)` 要到壳层执行时才可能同步送回 `LinkLost`，
        // 嵌套 turn 会在那一刻撤销这一代（`mux_machine.dart:541-554`）。
        // 内核这里已经发出动作、撤不回来，所以给每条投影发一张绑定该代次的
        // 票据：壳层执行前 `ClaimAction`，内核按真实代次/链路校验后才允许执行；
        // 嵌套 loss/close 会撤销这些票（pin 的 ref 随之释放），旧广播就不会
        // 落到壳层上。
        let generation_number = generation.number;
        let publish_ticket = self.new_local_ticket(
            TicketKind::PublishGeneration {
                number: generation_number,
            },
            Vec::new(),
        );
        let receipt_ticket = self.new_local_ticket(
            TicketKind::PublishHostEvent {
                generation: Some(generation_number),
            },
            vec![event_ref],
        );
        out.push(CoreMuxAction::PublishGeneration {
            info: generation,
            ticket: publish_ticket,
        });
        out.push(CoreMuxAction::PublishHostEvent {
            event: event_ref,
            generation: Some(generation_number),
            ticket: receipt_ticket,
        });
        // 输入路径已为 receipt 登记过业务所有权；现在交给票据 pin 独占，
        // 只有票据结算（ActionDone / 撤销）才真正释放。
        self.release(event_ref);
    }

    fn push_pending_request(&mut self, request_id: &CoreMuxRequestId) {
        // Dart 的 Map 对已存在的键只覆盖值、保留首次插入位置。
        if !self.pending_requests.iter().any(|seen| seen == &request_id.0) {
            self.pending_requests.push(request_id.0.clone());
        }
    }

    // -- 断线、重试、连接 -------------------------------------------------

    /// `_handleLoss`（`mux.dart:472-494`）：清当前链路/代次，失败已派发流，
    /// 保留排队 open 等下一次 ready。
    fn handle_loss(
        &mut self,
        failure: CoreMuxError,
        now: u64,
        out: &mut Vec<CoreMuxAction>,
    ) {
        self.cleanup_loss(&failure, out);

        if self.closed {
            return;
        }
        if self.running && self.config.auto_reconnect {
            self.set_phase(CoreMuxConnectionState::Reconnecting, out);
            self.schedule_retry(now, out);
        } else {
            self.set_phase(CoreMuxConnectionState::Idle, out);
            self.fail_waiters(&failure, out);
        }
    }

    /// 断线清理本身，不含重连/停连决策。显式重连也走这里：它需要清理但
    /// 不需要退避（Dart `reconnect()` 取消除退避后立刻连接）。
    fn cleanup_loss(&mut self, failure: &CoreMuxError, out: &mut Vec<CoreMuxAction>) {
        if let Some(link) = self.live_link() {
            // 链路没了：它上面所有未结算的动作票都失去意义，pin 必须归还。
            // `CloseLink` 是例外（不在这个集合里），retired 后仍要能 claim。
            self.settle_link_tickets(link);
        }
        self.link = None;

        if let Some(generation) = self.current_generation.take() {
            // 旧代次的广播/投影票据全部作废，nested loss 之后不会再落地。
            self.revoke_generation_tickets(generation.number);
            out.push(CoreMuxAction::RevokeGeneration(generation.number));
        }
        // 无代次的本地 receipt 同样随链路消失而失效。
        self.revoke_all_projection_tickets();
        if let Some(timer) = self.ready_timer.take() {
            out.push(CoreMuxAction::CancelTimer(timer));
        }
        self.pending_requests.clear();

        for id in std::mem::take(&mut self.stream_order) {
            if self.take_stream(&id).is_some() {
                out.push(CoreMuxAction::FailStream {
                    stream: CoreMuxStreamId(id),
                    error: failure.clone(),
                });
            }
        }
        self.open_in_flight = None;
        // 旧链路上的迟到 open 结果已经没有意义，别让它们堆在记录里。
        self.orphaned_open_effects.clear();
    }

    /// `_failWaiters`（`mux.dart:514-524`）：同时失败 waiters 与排队 open。
    fn fail_waiters(&mut self, error: &CoreMuxError, out: &mut Vec<CoreMuxAction>) {
        for entry in std::mem::take(&mut self.waiters) {
            if let Some(timer) = entry.timer {
                out.push(CoreMuxAction::CancelTimer(timer));
            }
            out.push(CoreMuxAction::FailWaiter {
                waiter: entry.id,
                error: error.clone(),
            });
        }
        for id in std::mem::take(&mut self.pending_opens) {
            if self.take_stream(&id).is_some() {
                out.push(CoreMuxAction::FailStream {
                    stream: CoreMuxStreamId(id),
                    error: error.clone(),
                });
            }
        }
        self.open_in_flight = None;
    }

    /// `_scheduleRetry`（`mux.dart:496-512`）：选档、递增重试计数、建状态，
    /// 然后请壳层采样 jitter；`ArmTimer` 在 `JitterSampled` 之后才发。
    fn schedule_retry(&mut self, _now: u64, out: &mut Vec<CoreMuxAction>) {
        if self.closed || !self.running || !self.config.auto_reconnect {
            let error = self
                .last_error
                .clone()
                .unwrap_or_else(|| error_carrier_lost("not connected"));
            self.fail_waiters(&error, out);
            self.set_phase(CoreMuxConnectionState::Idle, out);
            return;
        }

        let caps = &self.config.retry_caps_micros;
        // `CoreMuxConfig` 的字段是 pub，结构体字面量可以绕过 `new` 的非空断言，
        // 所以这里用饱和索引 + `get`，绝不 `len() - 1` 下溢。
        let last_index = caps.len().saturating_sub(1);
        let index = (self.retry_index as usize).min(last_index);
        let cap = caps.get(index).copied().unwrap_or(0);
        self.retry_index = self.retry_index.saturating_add(1);
        self.set_phase(
            if self.ever_connected {
                CoreMuxConnectionState::Reconnecting
            } else {
                CoreMuxConnectionState::Connecting
            },
            out,
        );

        let jitter = self.new_jitter();
        self.pending_jitter = Some(PendingJitter {
            jitter,
            cap_micros: cap,
        });
        out.push(CoreMuxAction::SampleJitter(jitter));
    }

    /// `_ensureConnecting`（`mux.dart:331-335`）：已有在途尝试/链路/退避时不重复。
    fn ensure_connecting(&mut self, _now: u64, out: &mut Vec<CoreMuxAction>) {
        // Unauthorized 必须等显式 `ReconnectRequested` 解锁（`mux.dart:392-397`）：
        // 任何自动路径（open 排队、退避、ready）都不能穿透它。
        if self.closed
            || self.phase == CoreMuxConnectionState::Unauthorized
            || self.pending_attempt.is_some()
            || self.link.is_some()
            || self.retry_timer.is_some()
        {
            return;
        }

        let attempt = CoreMuxAttemptToken(self.next_attempt);
        self.next_attempt = self
            .next_attempt
            .checked_add(1)
            .expect("attempt token space exhausted");
        let link = CoreMuxLinkToken(self.next_link);
        self.next_link = self
            .next_link
            .checked_add(1)
            .expect("link token space exhausted");
        let effect = self.new_effect();

        self.set_phase(
            if self.ever_connected {
                CoreMuxConnectionState::Reconnecting
            } else {
                CoreMuxConnectionState::Connecting
            },
            out,
        );
        self.pending_attempt = Some(PendingAttempt { attempt });
        self.register_ticket(
            CoreMuxTicketToken(effect.get()),
            TicketKind::OpenLink { attempt },
            Vec::new(),
        );
        out.push(CoreMuxAction::OpenLink {
            attempt,
            link,
            effect,
        });
    }
}

impl Default for CoreMuxKernel {
    fn default() -> Self {
        Self::new(CoreMuxConfig::new(
            15_000_000,
            15_000_000,
            vec![
                500_000, 1_000_000, 2_000_000, 4_000_000, 8_000_000, 10_000_000,
            ],
            true,
            false,
        ))
    }
}

// ---------------------------------------------------------------------------
// 数值辅助
// ---------------------------------------------------------------------------

/// `now + micros`，溢出时饱和：溢出只可能来自超长 timeout，语义上等价于
/// 「永不超时」，绝不 wrap 成过去时间。
fn deadline(now: u64, micros: u64) -> u64 {
    now.checked_add(micros).unwrap_or(u64::MAX)
}

/// Dart `Duration * num` 的取整语义：`(micros * factor).round()`，非负。
fn scale_micros(micros: u64, factor: f64) -> u64 {
    let scaled = micros as f64 * factor;
    if !scaled.is_finite() || scaled >= u64::MAX as f64 {
        return u64::MAX;
    }
    if scaled <= 0.0 {
        return 0;
    }
    scaled.round() as u64
}

// ---------------------------------------------------------------------------
// 单元测试：只覆盖纯状态转移，不触碰 I/O、时钟、RNG、FRB。
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    const T0: u64 = 1_000;

    fn kernel() -> CoreMuxKernel {
        CoreMuxKernel::default()
    }

    fn events_ref(n: u64) -> CoreMuxObjectRef {
        CoreMuxObjectRef::new(n)
    }

    fn ready_event(n: u64, client: &str) -> CoreMuxFrame {
        CoreMuxFrame::Host(CoreMuxHostEvent {
            event_ref: events_ref(n),
            kind: CoreMuxHostEventKind::Ready,
            request_id: None,
            ready: Some(CoreMuxReadyInfo {
                client_id: client.to_owned(),
                home: "/h".to_owned(),
            }),
        })
    }

    /// 动作标签投影，用于断言精确次序。
    fn labels(turn: &CoreMuxTurn) -> Vec<String> {
        turn.actions
            .iter()
            .map(|action| match action {
                CoreMuxAction::PublishState(state) => format!("state:{state:?}"),
                CoreMuxAction::CommitGeneration(info) => {
                    format!("commit:{}", info.number)
                }
                CoreMuxAction::RevokeGeneration(number) => format!("revoke:{number}"),
                CoreMuxAction::CompleteWaiter { waiter, generation } => {
                    format!("complete:{}:{}", waiter.0, generation.number)
                }
                CoreMuxAction::FailWaiter { waiter, .. } => format!("fail_waiter:{}", waiter.0),
                CoreMuxAction::OpenLink { attempt, link, .. } => {
                    format!("open_link:{}:{}", attempt.0, link.0)
                }
                CoreMuxAction::StartLink { link, .. } => format!("start_link:{}", link.0),
                CoreMuxAction::OpenEvents { stream, .. } => format!("open_events:{}", stream.0),
                CoreMuxAction::CloseLink { code, .. } => format!("close_link:{code}"),
                CoreMuxAction::OpenStream { stream, .. } => format!("open_stream:{}", stream.0),
                CoreMuxAction::SendItem { stream, .. } => format!("send_item:{}", stream.0),
                CoreMuxAction::EndUplink { stream, .. } => format!("end_uplink:{}", stream.0),
                CoreMuxAction::CancelStream { stream, .. } => format!("cancel_stream:{}", stream.0),
                CoreMuxAction::DeliverItem { stream, .. } => format!("deliver:{}", stream.0),
                CoreMuxAction::FinishStream(stream) => format!("finish:{}", stream.0),
                CoreMuxAction::FailStream { stream, .. } => format!("fail_stream:{}", stream.0),
                CoreMuxAction::SampleJitter(_) => "sample_jitter".to_owned(),
                CoreMuxAction::ArmTimer { purpose, .. } => format!("arm:{purpose:?}"),
                CoreMuxAction::CancelTimer(_) => "cancel_timer".to_owned(),
                CoreMuxAction::PublishGeneration { info, .. } => {
                    format!("publish_generation:{}", info.number)
                }
                CoreMuxAction::PublishHostEvent { event, .. } => {
                    format!("publish_host_event:{}", event.get())
                }
                CoreMuxAction::ReleaseObjects(refs) => {
                    let ids: Vec<String> =
                        refs.iter().map(|value| value.get().to_string()).collect();
                    format!("release:{}", ids.join(","))
                }
            })
            .collect()
    }

    /// 只允许释放引用，不允许任何状态转移。
    fn only_releases(turn: &CoreMuxTurn) -> bool {
        turn.actions
            .iter()
            .all(|action| matches!(action, CoreMuxAction::ReleaseObjects(_)))
    }

    /// 按标签逐项断言动作次序。
    fn assert_actions(turn: &CoreMuxTurn, expected: &[&str]) {
        let owned = labels(turn);
        let seen: Vec<&str> = owned.iter().map(String::as_str).collect();
        assert_eq!(seen, expected, "actual actions were {owned:?}");
    }

    /// 丢掉释放动作后的标签序列：用于断言状态转移次序而不被 ref 结算干扰。
    fn transitions(turn: &CoreMuxTurn) -> Vec<String> {
        labels(turn)
            .into_iter()
            .filter(|label| !label.starts_with("release:"))
            .collect()
    }

    fn open_stream_effect(turn: &CoreMuxTurn) -> CoreMuxEffectToken {
        turn.actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::OpenStream { effect, .. } => Some(*effect),
                _ => None,
            })
            .expect("turn must dispatch OpenStream")
    }

    fn find_jitter(turn: &CoreMuxTurn) -> CoreMuxJitterToken {
        turn.actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::SampleJitter(jitter) => Some(*jitter),
                _ => None,
            })
            .expect("turn must request a jitter sample")
    }

    fn find_open_link(turn: &CoreMuxTurn) -> (CoreMuxAttemptToken, CoreMuxLinkToken) {
        turn.actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::OpenLink { attempt, link, .. } => Some((*attempt, *link)),
                _ => None,
            })
            .expect("turn must emit OpenLink")
    }

    fn find_timer(turn: &CoreMuxTurn, purpose: CoreMuxTimerPurpose) -> CoreMuxTimerToken {
        turn.actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::ArmTimer {
                    timer,
                    purpose: seen,
                    ..
                } if *seen == purpose => Some(*timer),
                _ => None,
            })
            .expect("turn must arm the requested timer")
    }

    /// 允许上行（`supports_uplink`）的内核，用于 half-close 拓扑。
    fn duplex_kernel() -> CoreMuxKernel {
        CoreMuxKernel::new(CoreMuxConfig::new(
            15_000_000,
            15_000_000,
            vec![500_000, 1_000_000],
            true,
            true,
        ))
    }

    fn host_event(
        ref_id: u64,
        kind: CoreMuxHostEventKind,
        request_id: Option<&str>,
    ) -> CoreMuxFrame {
        CoreMuxFrame::Host(CoreMuxHostEvent {
            event_ref: events_ref(ref_id),
            kind,
            request_id: request_id.map(CoreMuxRequestId::new),
            ready: None,
        })
    }

    /// 从当前 `$events` 送入一个 host 帧。
    fn push_host(
        k: &mut CoreMuxKernel,
        link: CoreMuxLinkToken,
        events: &CoreMuxStreamId,
        ref_id: u64,
        kind: CoreMuxHostEventKind,
        request_id: Option<&str>,
    ) -> CoreMuxTurn {
        k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + ref_id,
            link,
            stream: events.clone(),
            frame: host_event(ref_id, kind, request_id),
        })
    }

    /// 把内核推进到「链路已 started、`$events` 已开」的状态。
    fn connect(k: &mut CoreMuxKernel, waiter: CoreMuxWaiterId) -> (CoreMuxLinkToken, CoreMuxStreamId) {
        let turn = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0,
            waiter,
            timeout_micros: None,
        });
        let (attempt, link) = find_open_link(&turn);
        assert_eq!(k.phase(), CoreMuxConnectionState::Connecting);

        k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 1,
            attempt,
            link,
        });

        let events = CoreMuxStreamId::new("$events");
        k.step(CoreMuxInput::LinkStarted {
            now_micros: T0 + 2,
            link,
            events_stream: events.clone(),
        });
        (link, events)
    }

    /// 走完首 ready，返回该 turn。
    fn accept_ready(
        k: &mut CoreMuxKernel,
        link: CoreMuxLinkToken,
        events: &CoreMuxStreamId,
        event_ref: u64,
    ) -> CoreMuxTurn {
        k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 3,
            link,
            stream: events.clone(),
            frame: ready_event(event_ref, "client-1"),
        })
    }

    #[test]
    fn first_ready_commits_generation_in_contract_order() {
        let mut k = kernel();
        let waiter = CoreMuxWaiterId::new(7);
        let (link, events) = connect(&mut k, waiter);

        // 连接中已登记 waiter 并获得即时 timeout（Dart `ready()` 的 per-call 超时）。
        assert_eq!(k.waiters_len(), 1);

        let turn = accept_ready(&mut k, link, &events, 100);
        assert!(turn.rejection.is_none());

        let seen = labels(&turn);
        // 合同次序：cancel ready timer → commit → connected → waiter →
        // pending opens（此处无）→ generation 广播 → receipt/host event。
        assert_eq!(seen[0], "cancel_timer");
        assert_eq!(seen[1], "commit:1");
        assert_eq!(seen[2], "state:Connected");
        assert_eq!(seen[3], format!("complete:{}:1", waiter.0));
        assert_eq!(seen[4], "publish_generation:1");
        assert_eq!(seen[5], "publish_host_event:100");
        // receipt 的 ref 由票据 pin 住，执行完毕（ActionDone）才释放。
        assert_eq!(seen.len(), 6);

        assert_eq!(k.phase(), CoreMuxConnectionState::Connected);
        assert_eq!(k.last_ready_generation_number(), 1);
        assert_eq!(k.current_generation().map(|info| info.number), Some(1));
        assert_eq!(k.waiters_len(), 0);

        let receipt_ticket = turn
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::PublishHostEvent { ticket, .. } => Some(*ticket),
                _ => None,
            })
            .expect("ready receipt must carry a ticket");
        let done = k.step(CoreMuxInput::ActionDone {
            now_micros: T0 + 4,
            ticket: receipt_ticket,
        });
        assert_actions(&done, &["release:100"]);
    }

    #[test]
    fn repeated_ready_after_commit_is_only_a_host_event() {
        let mut k = kernel();
        let waiter = CoreMuxWaiterId::new(1);
        let (link, events) = connect(&mut k, waiter);
        accept_ready(&mut k, link, &events, 100);

        let turn = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 10,
            link,
            stream: events,
            frame: ready_event(101, "client-1"),
        });
        assert_eq!(labels(&turn), vec!["publish_host_event:101"]);
        let ticket = turn
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::PublishHostEvent { ticket, .. } => Some(*ticket),
                _ => None,
            })
            .expect("host event must carry a ticket");
        let done = k.step(CoreMuxInput::ActionDone {
            now_micros: T0 + 11,
            ticket,
        });
        assert_actions(&done, &["release:101"]);
        // 重复 ready 绝不推进代次。
        assert_eq!(k.last_ready_generation_number(), 1);
    }

    #[test]
    fn stale_attempt_and_stale_link_never_resurrect() {
        let mut k = kernel();
        let turn = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0,
            waiter: CoreMuxWaiterId::new(1),
            timeout_micros: None,
        });
        let (attempt, link) = find_open_link(&turn);

        // 陈旧 attempt 的 open 失败不产生任何转移。
        let stale = k.step(CoreMuxInput::LinkOpenFailed {
            now_micros: T0 + 1,
            attempt: CoreMuxAttemptToken(attempt.0 + 99),
            failure: error_transport("stale"),
        });
        assert!(only_releases(&stale), "got {:?}", labels(&stale));
        assert_eq!(k.phase(), CoreMuxConnectionState::Connecting);

        k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 2,
            attempt,
            link,
        });
        let events = CoreMuxStreamId::new("$events");
        k.step(CoreMuxInput::LinkStarted {
            now_micros: T0 + 3,
            link,
            events_stream: events.clone(),
        });

        // 断线后用旧 link 上报的帧一律被丢弃。
        k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 4,
            link,
            failure: error_transport("lost"),
        });
        let stale_frame = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 5,
            link,
            stream: events,
            frame: ready_event(100, "client-1"),
        });
        assert!(only_releases(&stale_frame), "got {:?}", labels(&stale_frame));
        assert_eq!(k.last_ready_generation_number(), 0);
        assert!(k.current_generation().is_none());
    }

    #[test]
    fn stale_effect_outcome_has_no_side_effect() {
        let mut k = kernel();
        let waiter = CoreMuxWaiterId::new(1);
        let (link, events) = connect(&mut k, waiter);
        accept_ready(&mut k, link, &events, 100);

        let turn = k.step(CoreMuxInput::OpenStreamRequested {
            now_micros: T0 + 20,
            stream: CoreMuxStreamId::new("s1"),
            endpoint: "/session".to_owned(),
            payload: CoreMuxObjectRef::new(200),
        });
        let effect = turn
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::OpenStream { effect, .. } => Some(*effect),
                _ => None,
            })
            .expect("must dispatch OpenStream");

        // 陈旧 effect：既不能结算这条流，也不能重发。
        let stale = k.step(CoreMuxInput::IoOutcome {
            now_micros: T0 + 21,
            effect: CoreMuxEffectToken(effect.0 + 99),
            status: CoreMuxIoStatus::Ok,
            failure: None,
        });
        assert!(only_releases(&stale), "got {:?}", labels(&stale));

        // 真 effect 仍然有效，说明陈旧回灌没有消耗掉它。
        let ok = k.step(CoreMuxInput::IoOutcome {
            now_micros: T0 + 22,
            effect,
            status: CoreMuxIoStatus::Ok,
            failure: None,
        });
        assert!(ok.rejection.is_none());
    }

    fn request_open(k: &mut CoreMuxKernel, id: &str, ref_id: u64, now: u64) -> CoreMuxTurn {
        k.step(CoreMuxInput::OpenStreamRequested {
            now_micros: now,
            stream: CoreMuxStreamId::new(id),
            endpoint: "/session".to_owned(),
            payload: CoreMuxObjectRef::new(ref_id),
        })
    }

    /// 壳层在执行动作前的准入判断。返回内核的 grant/deny。
    fn claim(k: &mut CoreMuxKernel, ticket: CoreMuxTicketToken, now: u64) -> CoreMuxTurn {
        k.step(CoreMuxInput::ClaimAction {
            now_micros: now,
            ticket,
        })
    }

    fn open_ok(k: &mut CoreMuxKernel, effect: CoreMuxEffectToken, now: u64) -> CoreMuxTurn {
        let claim = claim(k, CoreMuxTicketToken(effect.get()), now);
        if claim.claim != Some(true) {
            // 已撤销：壳层不得执行，也不回 outcome。
            return claim;
        }
        k.step(CoreMuxInput::IoOutcome {
            now_micros: now,
            effect,
            status: CoreMuxIoStatus::Ok,
            failure: None,
        })
    }

    #[test]
    fn pending_opens_follow_request_order_one_at_a_time() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));

        // ready 之前登记三条：全部只排队，不派发。
        for (index, id) in ["s1", "s2", "s3"].iter().enumerate() {
            let ref_id = 300 + index as u64;
            let turn = request_open(&mut k, id, ref_id, T0 + 10 + index as u64);
            assert_eq!(transitions(&turn), Vec::<String>::new());
        }
        assert_eq!(k.pending_opens_len(), 3);

        // 首 ready：只派发队首，generation 广播仍在其后。
        let turn = accept_ready(&mut k, link, &events, 100);
        let order = transitions(&turn);
        let first_open = order
            .iter()
            .position(|label| label == "open_stream:s1")
            .expect("s1 must be dispatched");
        let publish = order
            .iter()
            .position(|label| label == "publish_generation:1")
            .expect("generation must be published");
        assert!(first_open < publish, "got {order:?}");
        assert!(!order.iter().any(|label| label == "open_stream:s2"));
        assert_eq!(k.pending_opens_len(), 2);

        // 逐项回灌：前一个 Ok 之后才派下一个。
        let effect = open_stream_effect(&turn);
        let next = open_ok(&mut k, effect, T0 + 40);
        assert_eq!(transitions(&next), vec!["open_stream:s2".to_owned()]);
        let effect = open_stream_effect(&next);
        let next = open_ok(&mut k, effect, T0 + 41);
        assert_eq!(transitions(&next), vec!["open_stream:s3".to_owned()]);
        let effect = open_stream_effect(&next);
        assert_eq!(transitions(&open_ok(&mut k, effect, T0 + 42)).len(), 0);
        assert_eq!(k.pending_opens_len(), 0);
    }

    #[test]
    fn loss_releases_only_dispatched_open_and_never_replays_it() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        let turn = request_open(&mut k, "s1", 301, T0 + 20);
        let in_flight = open_stream_effect(&turn);
        // 第二条还没派发（串行泵占着）。
        assert_eq!(
            transitions(&request_open(&mut k, "s2", 302, T0 + 21)),
            Vec::<String>::new()
        );
        assert_eq!(k.pending_opens_len(), 1);

        let lost = k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 22,
            link,
            failure: error_transport("lost"),
        });
        let seen = transitions(&lost);
        assert!(seen.iter().any(|label| label == "fail_stream:s1"));
        // 排队 open 不得因断线失败：它要等下一次 ready。
        assert!(!seen.iter().any(|label| label == "fail_stream:s2"));
        assert_eq!(k.pending_opens_len(), 1);

        // 已派发 open 的结果未知：迟到的 Ok 不得把它标成 opened 或重发。
        let stale = open_ok(&mut k, in_flight, T0 + 23);
        assert_eq!(transitions(&stale), Vec::<String>::new());
        assert_eq!(k.pending_opens_len(), 1);

        // 重连后的 ready 只补发从未派发的 s2。
        let turn = k.step(CoreMuxInput::ReconnectRequested { now_micros: T0 + 30 });
        let (attempt, link2) = find_open_link(&turn);
        k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 31,
            attempt,
            link: link2,
        });
        let events2 = CoreMuxStreamId::new("$events");
        k.step(CoreMuxInput::LinkStarted {
            now_micros: T0 + 32,
            link: link2,
            events_stream: events2.clone(),
        });
        let seen = transitions(&accept_ready(&mut k, link2, &events2, 101));
        assert!(seen.iter().any(|label| label == "open_stream:s2"), "got {seen:?}");
        assert!(!seen.iter().any(|label| label == "open_stream:s1"), "got {seen:?}");
    }

    #[test]
    fn dispatched_open_failure_is_terminal_and_never_replayed() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        let turn = request_open(&mut k, "s1", 307, T0 + 20);
        let effect = open_stream_effect(&turn);
        // 第二条排队，等 s1 结算后由泵放出。
        assert_eq!(
            transitions(&request_open(&mut k, "s2", 308, T0 + 21)),
            Vec::<String>::new()
        );

        let failed = k.step(CoreMuxInput::IoOutcome {
            now_micros: T0 + 22,
            effect,
            status: CoreMuxIoStatus::Failed,
            failure: Some(error_transport("open rejected")),
        });
        let seen = transitions(&failed);
        assert_eq!(seen[0], "fail_stream:s1");
        assert!(
            !seen.iter().any(|label| label == "open_stream:s1"),
            "a dispatched open must never be replayed: {seen:?}"
        );
        // 失败不阻塞串行泵：下一条排队 open 立刻派发。
        assert!(
            seen.iter().any(|label| label == "open_stream:s2"),
            "got {seen:?}"
        );
    }

    #[test]
    fn events_stream_failure_closes_with_4003_and_revokes_generation() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        let failed = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 30,
            link,
            stream: events,
            frame: CoreMuxFrame::Error(error_transport("events broken")),
        });
        let seen = transitions(&failed);
        assert!(
            seen.iter().any(|label| label == "close_link:4003"),
            "got {seen:?}"
        );
        assert!(seen.iter().any(|label| label == "revoke:1"), "got {seen:?}");
        assert!(k.current_generation().is_none());
        // ready 之后的 `$events` 失败要重连，而不是停在 connected。
        assert_eq!(k.phase(), CoreMuxConnectionState::Reconnecting);
    }

    #[test]
    fn queued_cancel_never_writes_to_the_wire() {
        let mut k = kernel();
        // 无链路时登记，流只排队。
        request_open(&mut k, "s1", 401, T0);
        assert_eq!(k.pending_opens_len(), 1);

        let turn = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 1,
            stream: CoreMuxStreamId::new("s1"),
        });
        assert_eq!(transitions(&turn), vec!["finish:s1".to_owned()]);
        assert_eq!(k.pending_opens_len(), 0);
    }

    #[test]
    fn dispatched_cancel_is_sent_at_most_once() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        let turn = request_open(&mut k, "s1", 402, T0 + 20);
        let effect = open_stream_effect(&turn);
        open_ok(&mut k, effect, T0 + 21);

        let cancel = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 22,
            stream: CoreMuxStreamId::new("s1"),
        });
        assert_eq!(
            transitions(&cancel),
            vec!["cancel_stream:s1".to_owned(), "finish:s1".to_owned()]
        );

        // 重复取消：流已不在表里，绝不二次上 wire。
        let again = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 23,
            stream: CoreMuxStreamId::new("s1"),
        });
        assert_eq!(transitions(&again), Vec::<String>::new());
    }

    #[test]
    fn half_close_ends_only_the_uplink() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        let turn = request_open(&mut k, "s1", 403, T0 + 20);
        let effect = open_stream_effect(&turn);
        open_ok(&mut k, effect, T0 + 21);

        let end = k.step(CoreMuxInput::EndUplinkRequested {
            now_micros: T0 + 22,
            stream: CoreMuxStreamId::new("s1"),
        });
        assert_eq!(transitions(&end), vec!["end_uplink:s1".to_owned()]);

        // end 之后仍可 send（合同 `mux_machine.dart:427-433`）。
        let send = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0 + 23,
            stream: CoreMuxStreamId::new("s1"),
            value: CoreMuxObjectRef::new(500),
        });
        assert!(send.rejection.is_none());
        assert_eq!(transitions(&send), vec!["send_item:s1".to_owned()]);

        // 下行不受上行 half-close 影响。
        let down = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 24,
            link,
            stream: CoreMuxStreamId::new("s1"),
            frame: CoreMuxFrame::Item(CoreMuxPayload::Ref(CoreMuxObjectRef::new(501))),
        });
        assert_eq!(transitions(&down), vec!["deliver:s1".to_owned()]);

        // 对端 end 才终结整条流。
        let peer_end = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 25,
            link,
            stream: CoreMuxStreamId::new("s1"),
            frame: CoreMuxFrame::End,
        });
        assert_eq!(transitions(&peer_end), vec!["finish:s1".to_owned()]);
    }

    #[test]
    fn ready_timeout_closes_with_4001_and_retries_without_reviving_generation() {
        let mut k = kernel();
        let turn = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0,
            waiter: CoreMuxWaiterId::new(1),
            timeout_micros: None,
        });
        let (attempt, link) = find_open_link(&turn);
        k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 1,
            attempt,
            link,
        });
        let events = CoreMuxStreamId::new("$events");
        let started = k.step(CoreMuxInput::LinkStarted {
            now_micros: T0 + 2,
            link,
            events_stream: events.clone(),
        });
        let timer = find_timer(&started, CoreMuxTimerPurpose::ReadyTimeout);

        let fired = k.step(CoreMuxInput::TimerFired {
            now_micros: T0 + 15_000_002,
            timer,
        });
        let seen = transitions(&fired);
        assert!(seen.iter().any(|label| label == "close_link:4001"), "got {seen:?}");
        assert!(seen.iter().any(|label| label == "sample_jitter"), "got {seen:?}");
        assert!(!seen.iter().any(|label| label == "commit:1"));
        // 首连超时仍走完整的 `_handleLoss` → `_scheduleRetry`：先发中间态
        // Reconnecting（`mux.dart:487-489`），随即被 `_scheduleRetry` 按
        // `_everConnected == false` 投影成 Connecting（`mux.dart:506`）。
        // 两者都必须出现且顺序固定；最终投影是 Connecting，不能是 Reconnecting。
        let reconnecting = seen.iter().position(|label| label == "state:Reconnecting");
        let connecting = seen.iter().position(|label| label == "state:Connecting");
        let (Some(reconnecting), Some(connecting)) = (reconnecting, connecting) else {
            panic!("expected both Reconnecting and Connecting, got {seen:?}");
        };
        assert!(reconnecting < connecting, "got {seen:?}");
        assert_eq!(k.phase(), CoreMuxConnectionState::Connecting);
        assert!(k.current_generation().is_none());

        // 超时的 timer 已经作废：再触发没有任何作用。
        let again = k.step(CoreMuxInput::TimerFired {
            now_micros: T0 + 15_000_003,
            timer,
        });
        assert_eq!(transitions(&again), Vec::<String>::new());
    }

    #[test]
    fn unauthorized_open_failure_is_terminal_for_waiters() {
        for status in [401u16, 403u16] {
            let mut k = kernel();
            let waiter = CoreMuxWaiterId::new(9);
            let turn = k.step(CoreMuxInput::ReadyRequested {
                now_micros: T0,
                waiter,
                timeout_micros: None,
            });
            let (attempt, _link) = find_open_link(&turn);

            let mut failure = CoreMuxError::new(CoreMuxErrorKind::Http, "refused");
            failure.http_status = Some(status);
            let refused = k.step(CoreMuxInput::LinkOpenFailed {
                now_micros: T0 + 1,
                attempt,
                failure,
            });

            let seen = transitions(&refused);
            assert!(
                seen.iter().any(|label| label == &format!("fail_waiter:{}", waiter.0)),
                "status {status}: got {seen:?}"
            );
            assert!(
                !seen.iter().any(|label| label == "sample_jitter"),
                "status {status}: must not retry"
            );
            assert_eq!(k.phase(), CoreMuxConnectionState::Unauthorized);
            assert!(k.last_error().is_some_and(CoreMuxError::is_unauthorized));

            // 拒绝态下新的 ready() 立刻失败，而不是加入等待集。
            let later = k.step(CoreMuxInput::ReadyRequested {
                now_micros: T0 + 2,
                waiter: CoreMuxWaiterId::new(10),
                timeout_micros: Some(1_000),
            });
            assert_eq!(
                transitions(&later),
                vec!["fail_waiter:10".to_owned()],
                "status {status}"
            );
            assert_eq!(k.waiters_len(), 0);
        }
    }

    #[test]
    fn close_is_terminal_and_idempotent() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        // s1 已派发（串行泵占着 in-flight），s2 仍排队：关闭必须两者都失败。
        let turn = request_open(&mut k, "s1", 404, T0 + 20);
        let _in_flight = open_stream_effect(&turn);
        assert_eq!(
            transitions(&request_open(&mut k, "s2", 405, T0 + 21)),
            Vec::<String>::new()
        );
        assert_eq!(k.pending_opens_len(), 1);

        let closed = k.step(CoreMuxInput::CloseRequested { now_micros: T0 + 30 });
        let seen = transitions(&closed);
        assert!(seen.iter().any(|label| label == "fail_stream:s1"), "got {seen:?}");
        assert!(seen.iter().any(|label| label == "fail_stream:s2"), "got {seen:?}");
        assert!(seen.iter().any(|label| label == "revoke:1"), "got {seen:?}");
        assert!(seen.iter().any(|label| label == "close_link:1000"), "got {seen:?}");
        assert_eq!(k.phase(), CoreMuxConnectionState::Closed);
        assert!(k.is_closed());

        // 幂等：第二次关闭没有任何动作。
        let again = k.step(CoreMuxInput::CloseRequested { now_micros: T0 + 31 });
        assert_eq!(transitions(&again), Vec::<String>::new());

        // 关闭后所有入口都不再产生状态转移。
        let after = k.step(CoreMuxInput::OpenStreamRequested {
            now_micros: T0 + 32,
            stream: CoreMuxStreamId::new("s3"),
            endpoint: "/session".to_owned(),
            payload: CoreMuxObjectRef::new(406),
        });
        assert_eq!(after.rejection, Some(CoreMuxRejection::MuxClosed));
        assert!(after.actions.is_empty());
    }

    #[test]
    fn pending_requests_keep_first_arrival_order() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);

        push_host(
            &mut k,
            link,
            &events,
            200,
            CoreMuxHostEventKind::ApprovalRequest,
            Some("b"),
        );
        push_host(
            &mut k,
            link,
            &events,
            201,
            CoreMuxHostEventKind::UserQuestionRequest,
            Some("a"),
        );
        // 已存在的 id 只保留首次位置。
        push_host(
            &mut k,
            link,
            &events,
            202,
            CoreMuxHostEventKind::PendingUnknown,
            Some("b"),
        );
        let ids: Vec<&str> = k.pending_requests().collect();
        assert_eq!(ids, vec!["b", "a"]);

        // 取消移除，不改变其余顺序。
        push_host(
            &mut k,
            link,
            &events,
            203,
            CoreMuxHostEventKind::RequestCancelled,
            Some("b"),
        );
        let ids: Vec<&str> = k.pending_requests().collect();
        assert_eq!(ids, vec!["a"]);

        // shell 解析后无条件发布 receipt 并清除 pending。
        let resolved = k.step(CoreMuxInput::ResolvePendingRequest {
            now_micros: T0 + 60,
            request_id: CoreMuxRequestId::new("a"),
            cancelled_event: CoreMuxObjectRef::new(210),
        });
        assert_eq!(
            transitions(&resolved),
            vec!["publish_host_event:210".to_owned()]
        );
        assert_eq!(k.pending_requests().count(), 0);
    }

    #[test]
    fn send_item_rejections_follow_capability_before_closed_state() {
        // 默认内核不支持 uplink：即便流不存在，也先报能力错误
        // （`mux.dart:578-585` 的检查次序）。
        let mut k = kernel();
        let rejected = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0,
            stream: CoreMuxStreamId::new("s1"),
            value: CoreMuxObjectRef::new(600),
        });
        assert_eq!(rejected.rejection, Some(CoreMuxRejection::UnsupportedUplink));
        assert!(rejected.actions.is_empty(), "rejection must not emit actions");

        // 拒绝 turn 不能释放 ref（合同 assert actions 为空）：顺延到下一个 turn。
        let next = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0 + 1,
            waiter: CoreMuxWaiterId::new(1),
            timeout_micros: None,
        });
        assert!(
            labels(&next).contains(&"release:600".to_owned()),
            "got {:?}",
            labels(&next)
        );

        // 有 uplink 能力但流不存在：报 stream closed。
        let mut k = duplex_kernel();
        let rejected = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0,
            stream: CoreMuxStreamId::new("ghost"),
            value: CoreMuxObjectRef::new(601),
        });
        assert_eq!(rejected.rejection, Some(CoreMuxRejection::StreamClosed));
        assert!(rejected.actions.is_empty());
    }

    #[test]
    fn waiter_timeout_fails_only_the_matching_waiter() {
        let mut k = kernel();
        let first = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0,
            waiter: CoreMuxWaiterId::new(1),
            timeout_micros: Some(1_000),
        });
        let timer = find_timer(&first, CoreMuxTimerPurpose::WaiterTimeout);
        // 第二个 waiter 不带超时，不得被前者的定时器牵连。
        k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0 + 1,
            waiter: CoreMuxWaiterId::new(2),
            timeout_micros: None,
        });
        assert_eq!(k.waiters_len(), 2);

        let timed_out = k.step(CoreMuxInput::TimerFired {
            now_micros: T0 + 1_001,
            timer,
        });
        assert_eq!(
            transitions(&timed_out),
            vec!["cancel_timer".to_owned(), "fail_waiter:1".to_owned()]
        );
        assert_eq!(k.waiters_len(), 1);

        // 同一个定时器只结算一次；迟到/重复的 fired 不得牵连还活着的 waiter 2。
        let again = k.step(CoreMuxInput::TimerFired {
            now_micros: T0 + 1_002,
            timer,
        });
        assert_eq!(transitions(&again), Vec::<String>::new());
        assert_eq!(k.waiters_len(), 1);
    }

    #[test]
    fn retry_backoff_delay_stays_within_half_to_full_cap() {
        let mut k = kernel();
        let (link, _) = connect(&mut k, CoreMuxWaiterId::new(1));

        // 断线后 `_scheduleRetry`（`mux.dart:496-512`）先抽样、再武装退避定时器。
        let turn = k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 10,
            link,
            failure: error_transport("link lost"),
        });
        let jitter = find_jitter(&turn);

        // 陈旧样本（token 已被取代）不得武装任何定时器，也不得有任何状态转移。
        let stale = k.step(CoreMuxInput::JitterSampled {
            now_micros: T0 + 11,
            jitter: CoreMuxJitterToken(jitter.0 + 99),
            sample: 0.0,
        });
        assert_actions(&stale, &[]);

        // `sample == 0` 取下半区间：`cap * 0.5`，第一档 cap 为 500_000µs。
        let turn = k.step(CoreMuxInput::JitterSampled {
            now_micros: T0 + 12,
            jitter,
            sample: 0.0,
        });
        let deadline = turn
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::ArmTimer {
                    deadline_micros,
                    purpose: CoreMuxTimerPurpose::RetryBackoff,
                    ..
                } => Some(*deadline_micros),
                _ => None,
            })
            .expect("backoff timer must be armed");
        assert_eq!(deadline, T0 + 12 + 250_000);

        // 同一样本被消费后，重复回灌不再产生动作。
        let again = k.step(CoreMuxInput::JitterSampled {
            now_micros: T0 + 13,
            jitter,
            sample: 0.9,
        });
        assert_actions(&again, &[]);
    }

    #[test]
    fn reconnect_commits_a_new_generation_number() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(1));
        accept_ready(&mut k, link, &events, 100);
        assert_eq!(k.last_ready_generation_number(), 1);

        let turn = k.step(CoreMuxInput::ReconnectRequested { now_micros: T0 + 30 });
        let seen = transitions(&turn);
        assert!(seen.iter().any(|label| label == "close_link:4000"), "got {seen:?}");
        assert!(seen.iter().any(|label| label == "revoke:1"), "got {seen:?}");

        let (attempt, link2) = find_open_link(&turn);
        k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 31,
            attempt,
            link: link2,
        });
        let events2 = CoreMuxStreamId::new("$events");
        k.step(CoreMuxInput::LinkStarted {
            now_micros: T0 + 32,
            link: link2,
            events_stream: events2.clone(),
        });
        let turn = accept_ready(&mut k, link2, &events2, 101);
        let seen = transitions(&turn);
        assert!(seen.iter().any(|label| label == "commit:2"), "got {seen:?}");
        assert_eq!(k.last_ready_generation_number(), 2);

        // 旧链路的帧不得复活旧代次。
        let stale = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 40,
            link,
            stream: events,
            frame: ready_event(102, "client-1"),
        });
        assert!(only_releases(&stale), "got {:?}", labels(&stale));
        assert_eq!(k.last_ready_generation_number(), 2);
    }

    /// P1-1：泵里那条 open 在 outcome 之前就被下行 `End` 终结时，它的 effect
    /// 仍要被结算并推进泵，后续 open 不得永远排队。
    #[test]
    fn ended_open_before_outcome_still_advances_the_open_pump() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        accept_ready(&mut k, link, &events, 100);

        let first = request_open(&mut k, "s1", 410, T0 + 20);
        let first_effect = open_stream_effect(&first);
        let queued = request_open(&mut k, "s2", 411, T0 + 21);
        assert!(transitions(&queued).is_empty(), "got {:?}", labels(&queued));
        assert_eq!(k.pending_opens_len(), 1);

        // s1 的 open 还在途，下行就先终结了它。
        let ended = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 22,
            link,
            stream: CoreMuxStreamId::new("s1"),
            frame: CoreMuxFrame::End,
        });
        assert_eq!(
            transitions(&ended),
            vec!["finish:s1".to_owned(), "open_stream:s2".to_owned()],
            "got {:?}",
            labels(&ended)
        );

        // 迟到的 s1 outcome 只推进泵，绝不重放已终结的 open。
        let late = open_ok(&mut k, first_effect, T0 + 23);
        assert!(transitions(&late).is_empty(), "got {:?}", labels(&late));
        assert_eq!(k.pending_opens_len(), 0);
    }

    /// P1-2：`OpenStream(s2)` 必须先于 s1 的上行冲掉。否则执行 `SendItem(s1)`
    /// 时重入取消 s2，外层还会补一条建立在失效中间态上的 `OpenStream(s2)`。
    #[test]
    fn open_pump_precedes_uplink_flush_for_reentrant_cancel() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        accept_ready(&mut k, link, &events, 100);

        let opened = request_open(&mut k, "s1", 510, T0 + 20);
        let first_effect = open_stream_effect(&opened);

        // Opening 期间的上行只入队，等 open 结算再冲。
        let sent = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0 + 21,
            stream: CoreMuxStreamId::new("s1"),
            value: CoreMuxObjectRef::new(500),
        });
        assert!(sent.actions.is_empty(), "got {:?}", labels(&sent));

        let queued = request_open(&mut k, "s2", 511, T0 + 22);
        assert!(transitions(&queued).is_empty(), "got {:?}", labels(&queued));

        let settled = open_ok(&mut k, first_effect, T0 + 23);
        let seen = transitions(&settled);
        let pump = seen.iter().position(|label| label == "open_stream:s2");
        let flush = seen.iter().position(|label| label == "send_item:s1");
        assert!(pump.is_some(), "got {seen:?}");
        assert!(flush.is_some(), "got {seen:?}");
        assert!(pump < flush, "pump must precede flush: {seen:?}");

        // 取消已派发的 s2 是合法 wire cancel：壳层先 claim（carrier 被调用），
        // 再取消；否则内核只本地终结、不上 wire。外层不会再补 `OpenStream(s2)`。
        let second_effect = open_stream_effect(&settled);
        assert_eq!(
            claim(&mut k, CoreMuxTicketToken(second_effect.get()), T0 + 24).claim,
            Some(true)
        );
        let cancelled = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 25,
            stream: CoreMuxStreamId::new("s2"),
        });
        assert_eq!(
            transitions(&cancelled),
            vec!["cancel_stream:s2".to_owned(), "finish:s2".to_owned()],
            "got {:?}",
            labels(&cancelled)
        );
        let late = open_ok(&mut k, second_effect, T0 + 26);
        assert!(transitions(&late).is_empty(), "got {:?}", labels(&late));
    }

    /// P1-3：ready 的后续动作绑定它所属的代次；该代次被同步撤销后必须可判定
    /// 失效，桥接层据此丢弃旧广播而不是猜 `opening`。
    #[test]
    fn ready_continuation_is_bound_to_its_generation() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        let turn = accept_ready(&mut k, link, &events, 100);

        let committed = turn.actions.iter().any(|action| {
            matches!(action, CoreMuxAction::PublishGeneration { info, .. } if info.number == 1)
        });
        assert!(committed, "got {:?}", labels(&turn));
        let receipt = turn.actions.iter().find_map(|action| match action {
            CoreMuxAction::PublishHostEvent {
                event, generation, ..
            } if event.get() == 100 => Some(*generation),
            _ => None,
        });
        assert_eq!(receipt, Some(Some(1)), "got {:?}", labels(&turn));
        assert!(k.is_generation_current(1));

        // 同步重入的 loss 撤销了这一代：此后任何旧代次广播都必须被丢弃。
        let lost = k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 4,
            link,
            failure: error_carrier_lost("dropped"),
        });
        let seen = labels(&lost);
        assert!(seen.iter().any(|label| label == "revoke:1"), "got {seen:?}");
        assert!(!k.is_generation_current(1));
        assert!(k.current_generation().is_none());
    }

    /// P1-4：`$events` 首项不是 ready 是协议失败：4002 关链路，不广播该事件。
    #[test]
    fn first_host_event_before_ready_fails_with_4002() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));

        let turn = push_host(
            &mut k,
            link,
            &events,
            120,
            CoreMuxHostEventKind::ApprovalRequest,
            Some("req-1"),
        );
        let seen = labels(&turn);
        assert!(
            seen.iter().any(|label| label == "close_link:4002"),
            "got {seen:?}"
        );
        assert!(
            !seen
                .iter()
                .any(|label| label.starts_with("publish_host_event")),
            "got {seen:?}"
        );
        assert!(k.current_generation().is_none());
        assert_eq!(
            k.last_error().map(|error| error.kind),
            Some(CoreMuxErrorKind::Protocol)
        );
        // 与兄弟 `ready_timeout_...` 一致：首连失败也走 `_handleLoss` →
        // `_scheduleRetry`，先投影中间态 Reconnecting，再因 `_everConnected == false`
        // 落到 Connecting（`mux.dart:487-489`、`mux.dart:506`）。
        let reconnecting = seen.iter().position(|label| label == "state:Reconnecting");
        let connecting = seen.iter().position(|label| label == "state:Connecting");
        assert!(
            matches!((reconnecting, connecting), (Some(r), Some(c)) if r < c),
            "got {seen:?}"
        );
        assert_eq!(k.phase(), CoreMuxConnectionState::Connecting);
    }

    /// P1-5：401/403 之后的 open 只能排队；只有显式重连才解锁新连接。
    #[test]
    fn unauthorized_phase_queues_opens_until_explicit_reconnect() {
        let mut k = kernel();
        let turn = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0,
            waiter: CoreMuxWaiterId::new(9),
            timeout_micros: None,
        });
        let (attempt, _) = find_open_link(&turn);

        let mut refusal = CoreMuxError::new(CoreMuxErrorKind::Http, "refused");
        refusal.http_status = Some(401);
        k.step(CoreMuxInput::LinkOpenFailed {
            now_micros: T0 + 1,
            attempt,
            failure: refusal,
        });
        assert_eq!(k.phase(), CoreMuxConnectionState::Unauthorized);

        // open 不得穿透 Unauthorized：不建链、不产生动作，只排队。
        let queued = request_open(&mut k, "s1", 412, T0 + 10);
        assert!(queued.actions.is_empty(), "got {:?}", labels(&queued));
        assert_eq!(k.pending_opens_len(), 1);
        assert_eq!(k.phase(), CoreMuxConnectionState::Unauthorized);

        let reconnect = k.step(CoreMuxInput::ReconnectRequested {
            now_micros: T0 + 11,
        });
        let seen = labels(&reconnect);
        assert!(
            seen.iter().any(|label| label.starts_with("open_link:")),
            "got {seen:?}"
        );
        let (attempt, link) = find_open_link(&reconnect);

        k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 12,
            attempt,
            link,
        });
        let events = CoreMuxStreamId::new("$events");
        k.step(CoreMuxInput::LinkStarted {
            now_micros: T0 + 13,
            link,
            events_stream: events.clone(),
        });
        let ready = accept_ready(&mut k, link, &events, 101);
        let seen = labels(&ready);
        assert!(
            seen.iter().any(|label| label == "open_stream:s1"),
            "got {seen:?}"
        );
        assert_eq!(k.pending_opens_len(), 0);
    }

    /// P1-6：Close 清掉 attempt 之后迟到成功的 link 必须被真的关掉，
    /// 不能因为「已不是 current」就静默泄漏一条物理链路。
    #[test]
    fn late_link_opened_after_close_is_closed_with_1000() {
        let mut k = kernel();
        let turn = k.step(CoreMuxInput::ReadyRequested {
            now_micros: T0,
            waiter: CoreMuxWaiterId::new(7),
            timeout_micros: None,
        });
        let (attempt, link) = find_open_link(&turn);

        k.step(CoreMuxInput::CloseRequested { now_micros: T0 + 1 });
        assert_eq!(k.phase(), CoreMuxConnectionState::Closed);

        let late = k.step(CoreMuxInput::LinkOpened {
            now_micros: T0 + 2,
            attempt,
            link,
        });
        assert_actions(&late, &["close_link:1000"]);
    }

    /// P1-7：上行 effect 失败必须终结它自己那条流并回收 ref，不得掉进
    /// 「未知 effect」静默丢弃。
    #[test]
    fn send_failure_fails_its_own_stream_and_reclaims_refs() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        accept_ready(&mut k, link, &events, 100);

        let opened = request_open(&mut k, "s1", 600, T0 + 20);
        open_ok(&mut k, open_stream_effect(&opened), T0 + 21);

        let sent = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0 + 22,
            stream: CoreMuxStreamId::new("s1"),
            value: CoreMuxObjectRef::new(601),
        });
        assert_eq!(
            transitions(&sent),
            vec!["send_item:s1".to_owned()],
            "got {:?}",
            labels(&sent)
        );
        let effect = sent
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::SendItem { effect, .. } => Some(*effect),
                _ => None,
            })
            .expect("turn must dispatch SendItem");

        let failed = k.step(CoreMuxInput::IoOutcome {
            now_micros: T0 + 23,
            effect,
            status: CoreMuxIoStatus::Failed,
            failure: Some(error_transport("send failed")),
        });
        assert_eq!(
            transitions(&failed),
            vec!["fail_stream:s1".to_owned()],
            "got {:?}",
            labels(&failed)
        );

        // 流已终结：后续上行按 `StreamClosed` 拒绝，不再复用旧 effect。
        let after = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0 + 24,
            stream: CoreMuxStreamId::new("s1"),
            value: CoreMuxObjectRef::new(602),
        });
        assert_eq!(after.rejection, Some(CoreMuxRejection::StreamClosed));
    }

    /// P1-8：迟到 / 被忽略的输入 ref 恰好回收一次，且不得越界释放当前对象。
    #[test]
    fn ignored_late_failures_release_each_ref_exactly_once() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        accept_ready(&mut k, link, &events, 100);

        // 早已不存在的 attempt：failure 上的 ref 归内核结算。同一个对象同时
        // 出现在 details 与 cause 时只算一个所有者，恰好释放一次。
        let mut stale = CoreMuxError::new(CoreMuxErrorKind::Transport, "stale attempt");
        stale.details = CoreMuxPayload::Ref(CoreMuxObjectRef::new(700));
        stale.cause = CoreMuxPayload::Ref(CoreMuxObjectRef::new(700));
        let turn = k.step(CoreMuxInput::LinkOpenFailed {
            now_micros: T0 + 20,
            attempt: CoreMuxAttemptToken::new(99),
            failure: stale,
        });
        assert_actions(&turn, &["release:700"]);

        // 未知 link 的 loss：同样结算，且不影响当前连接的相位。
        let mut stale_loss = CoreMuxError::new(CoreMuxErrorKind::CarrierLost, "stale link");
        stale_loss.cause = CoreMuxPayload::Ref(CoreMuxObjectRef::new(701));
        let turn = k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 21,
            link: CoreMuxLinkToken::new(99),
            failure: stale_loss,
        });
        assert_actions(&turn, &["release:701"]);
        assert_eq!(k.phase(), CoreMuxConnectionState::Connected);

        // `$events` 上的 item 不是协议帧：只释放，不关链路、不广播。
        let turn = k.step(CoreMuxInput::FrameReceived {
            now_micros: T0 + 22,
            link,
            stream: events,
            frame: CoreMuxFrame::Item(CoreMuxPayload::Ref(CoreMuxObjectRef::new(702))),
        });
        assert_actions(&turn, &["release:702"]);
        assert!(k.current_generation().is_some());
        assert_eq!(k.phase(), CoreMuxConnectionState::Connected);
    }

    /// P1-9：有效 loss 必须把失败投影到 `last_error`，而不是只走内部清理。
    #[test]
    fn link_lost_records_last_error() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        accept_ready(&mut k, link, &events, 100);

        k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 5,
            link,
            failure: error_transport("cable pulled"),
        });
        assert_eq!(
            k.last_error().map(|error| error.message.as_str()),
            Some("cable pulled")
        );
        assert_eq!(k.phase(), CoreMuxConnectionState::Reconnecting);
    }

    /// 轨迹 A：`a` 的缓存上行与 `b` 的 open 在同一个 turn 里派出。执行 `OpenStream(b)`
    /// 时同步取消 `a`，`a` 已被移出流表；外层 shell 回来还想执行 `SendItem(a)` 时
    /// 内核必须 deny，绝不能在一个已终结的流上写 wire。
    #[test]
    fn reentrant_cancel_denies_the_stale_send_ticket() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(3));
        accept_ready(&mut k, link, &events, 100);

        // `a` 的 open 在途：上行只能入队（a 的缓存上行）。
        let opened = request_open(&mut k, "a", 700, T0 + 20);
        let a_effect = open_stream_effect(&opened);
        let queued_send = k.step(CoreMuxInput::SendItemRequested {
            now_micros: T0 + 21,
            stream: CoreMuxStreamId::new("a"),
            value: CoreMuxObjectRef::new(701),
        });
        assert!(queued_send.actions.is_empty(), "got {:?}", labels(&queued_send));

        // `b` 排队。
        let queued_b = request_open(&mut k, "b", 702, T0 + 22);
        assert!(transitions(&queued_b).is_empty(), "got {:?}", labels(&queued_b));

        // `a` 的 open 成功：先派 `b`，再冲 `a` 的上行。
        let settled = open_ok(&mut k, a_effect, T0 + 23);
        let seen = transitions(&settled);
        let pump = seen
            .iter()
            .position(|label| label == "open_stream:b")
            .expect("b must be dispatched");
        let flush = seen
            .iter()
            .position(|label| label == "send_item:a")
            .expect("a's cached uplink must be flushed");
        assert!(pump < flush, "pump must precede flush: {seen:?}");

        let b_effect = open_stream_effect(&settled);
        let a_send_ticket = settled
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::SendItem { effect, .. } => Some(CoreMuxTicketToken(effect.get())),
                _ => None,
            })
            .expect("turn must carry SendItem(a)");

        // 壳层执行 `OpenStream(b)` 时同步取消 `a`：`a` 被移出流表。
        assert_eq!(
            claim(&mut k, CoreMuxTicketToken(b_effect.get()), T0 + 24).claim,
            Some(true)
        );
        let cancelled = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 25,
            stream: CoreMuxStreamId::new("a"),
        });
        // `a` 已 Opened，取消会合法上 wire；但它的 send 票已经作废。
        assert!(
            transitions(&cancelled).iter().any(|label| label == "cancel_stream:a"),
            "got {:?}",
            labels(&cancelled)
        );

        // 外层 shell 回来还想执行 `SendItem(a)`：必须 deny。
        assert_eq!(claim(&mut k, a_send_ticket, T0 + 26).claim, Some(false));
    }

    /// 轨迹 B：`a` 已 claim（在途、结果未知），取消它欠一次 wire cancel，同时泵出
    /// `b(p)`。执行 wire cancel 时同步取消 `b`，`b` 还没 claim，只本地终结；外层
    /// shell 回来还想执行 `OpenStream(b)` 必须 deny，且 `p` 恰好释放一次。
    #[test]
    fn reentrant_cancel_of_dispatched_open_denies_the_outer_open_ticket() {
        let mut k = duplex_kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(4));
        accept_ready(&mut k, link, &events, 100);

        let first = request_open(&mut k, "a", 710, T0 + 20);
        let a_effect = open_stream_effect(&first);
        // `a` 已 claim：carrier 被调用，结果未知。
        assert_eq!(
            claim(&mut k, CoreMuxTicketToken(a_effect.get()), T0 + 21).claim,
            Some(true)
        );
        let queued = request_open(&mut k, "b", 711, T0 + 22);
        assert!(transitions(&queued).is_empty(), "got {:?}", labels(&queued));

        // 取消 `a`：欠一次 wire cancel；泵同时放出 `b(p)`。
        let cancelled = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 23,
            stream: CoreMuxStreamId::new("a"),
        });
        assert_eq!(
            transitions(&cancelled),
            vec![
                "cancel_stream:a".to_owned(),
                "finish:a".to_owned(),
                "open_stream:b".to_owned()
            ],
            "got {:?}",
            labels(&cancelled)
        );
        let b_ticket = CoreMuxTicketToken(open_stream_effect(&cancelled).get());

        // 执行 wire cancel 时同步取消 `b`（内核尚未 claim 它）：只本地终结，
        // 不上 wire，但 payload 必须在这一次 turn 里归还。
        let inner = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 24,
            stream: CoreMuxStreamId::new("b"),
        });
        let inner_seen = labels(&inner);
        assert_eq!(
            transitions(&inner),
            vec!["finish:b".to_owned()],
            "got {inner_seen:?}"
        );
        assert_eq!(
            inner_seen
                .iter()
                .filter(|label| label.as_str() == "release:711")
                .count(),
            1,
            "payload must be reclaimed exactly once: {inner_seen:?}"
        );

        // 外层 shell 回来还想 OpenStream(b)：ref 已失效，必须 deny。
        assert_eq!(claim(&mut k, b_ticket, T0 + 25).claim, Some(false));
        assert!(labels(&claim(&mut k, b_ticket, T0 + 26)).is_empty());
    }

    /// 单票只 grant 一次：重复 claim 不能再次放行，也不能重复产生副作用。
    #[test]
    fn repeat_claim_never_grants_twice() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(5));
        accept_ready(&mut k, link, &events, 100);

        let turn = request_open(&mut k, "s1", 720, T0 + 20);
        let ticket = CoreMuxTicketToken(open_stream_effect(&turn).get());
        assert_eq!(claim(&mut k, ticket, T0 + 21).claim, Some(true));

        let again = claim(&mut k, ticket, T0 + 22);
        assert_eq!(again.claim, Some(false));
        assert!(
            again
                .actions
                .iter()
                .all(|action| matches!(action, CoreMuxAction::ReleaseObjects(_))),
            "repeat claim must not emit work: {:?}",
            labels(&again)
        );
    }

    /// ready 的广播票绑定真实代次：同步重入的 loss 撤销它之后，外层拿旧票 claim
    /// 必须被拒，旧广播不得落到壳层上。
    #[test]
    fn nested_loss_revokes_the_ready_broadcast_tickets() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(6));
        let ready = accept_ready(&mut k, link, &events, 100);
        let publish_ticket = ready
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::PublishGeneration { ticket, .. } => Some(*ticket),
                _ => None,
            })
            .expect("ready must publish its generation");
        let receipt_ticket = ready
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::PublishHostEvent { ticket, .. } => Some(*ticket),
                _ => None,
            })
            .expect("ready must publish its receipt");

        let lost = k.step(CoreMuxInput::LinkLost {
            now_micros: T0 + 4,
            link,
            failure: error_carrier_lost("nested loss"),
        });
        assert!(labels(&lost).iter().any(|label| label == "revoke:1"));

        assert_eq!(claim(&mut k, publish_ticket, T0 + 5).claim, Some(false));
        assert_eq!(claim(&mut k, receipt_ticket, T0 + 6).claim, Some(false));
    }

    /// `CloseLink` 是持久清理票：链路已 retired、状态已 Closed，仍然可 claim，
    /// 否则那条 socket 永远关不掉；结算之后不再二次 grant。
    #[test]
    fn retired_close_link_ticket_is_still_claimable() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(7));
        accept_ready(&mut k, link, &events, 100);

        let closed = k.step(CoreMuxInput::CloseRequested { now_micros: T0 + 30 });
        let ticket = closed
            .actions
            .iter()
            .find_map(|action| match action {
                CoreMuxAction::CloseLink { effect, .. } => {
                    Some(CoreMuxTicketToken(effect.get()))
                }
                _ => None,
            })
            .expect("close must emit CloseLink");
        assert_eq!(k.phase(), CoreMuxConnectionState::Closed);

        let grant = claim(&mut k, ticket, T0 + 31);
        assert_eq!(grant.claim, Some(true), "retired link must still close");

        k.step(CoreMuxInput::IoOutcome {
            now_micros: T0 + 32,
            effect: CoreMuxEffectToken(ticket.get()),
            status: CoreMuxIoStatus::Ok,
            failure: None,
        });
        assert_eq!(claim(&mut k, ticket, T0 + 33).claim, Some(false));
    }

    /// 票据对 payload 的所有权：撤销与结算各恰好归还一次。合法的 ref `0`
    /// （Dart 侧的 `Ref(null)` 投影）也必须原样走完，不能被当成「空」跳过。
    #[test]
    fn revoked_and_settled_tickets_release_each_payload_exactly_once() {
        let mut k = kernel();
        let (link, events) = connect(&mut k, CoreMuxWaiterId::new(8));
        accept_ready(&mut k, link, &events, 100);

        // 未 claim 就取消：本地终结，payload 恰好释放一次。
        let first = request_open(&mut k, "s1", 0, T0 + 20);
        let first_ticket = CoreMuxTicketToken(open_stream_effect(&first).get());
        let cancelled = k.step(CoreMuxInput::CancelStreamRequested {
            now_micros: T0 + 21,
            stream: CoreMuxStreamId::new("s1"),
        });
        let seen = labels(&cancelled);
        assert_eq!(
            seen.iter()
                .filter(|label| label.as_str() == "release:0")
                .count(),
            1,
            "got {seen:?}"
        );
        // 作废的票不能再 grant，也不会重复释放。
        assert_eq!(claim(&mut k, first_ticket, T0 + 22).claim, Some(false));
        assert!(labels(&open_ok(&mut k, CoreMuxEffectToken(first_ticket.get()), T0 + 23)).is_empty());

        // 已 claim 并成功：pin 与业务所有权各归还一次，合计恰好一次。
        let second = request_open(&mut k, "s2", 0, T0 + 24);
        let ok = open_ok(&mut k, open_stream_effect(&second), T0 + 25);
        let seen = labels(&ok);
        assert_eq!(
            seen.iter()
                .filter(|label| label.as_str() == "release:0")
                .count(),
            1,
            "got {seen:?}"
        );
    }
}

