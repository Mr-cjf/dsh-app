//! Mux ready 握手与就绪代次：纯状态，无 I/O、无时钟、无 JSON。
//!
//! 对应 `dsh-app/packages/dsh_client/lib/src/mux.dart` 里 `DshMux` 的 ready
//! 分支：`_onEventsFrame`（`mux.dart:360-417`，首项判定在 `:378-403`）的
//! `_generation == null` 一段、`_handleLoss`（`mux.dart:426-446`）、`close`
//! （`mux.dart:245-272`）以及 `generation` / `lastReadyGenerationNumber`
//! （`mux.dart:161-168`）。
//!
//! 规则照搬 Dart：
//!
//! - 只有「当前尝试」的 `$events` 流**首个**已解析事件是 `HostReadyEvent`
//!   才成立一代（`mux.dart:379-383`）；首项不是 ready 视为协议失败，不造代次。
//! - 已成立代次后，同一流上的后续 ready 只是普通 host event，不再增号
//!   （`:379` 的 `_generation == null` 闸门）。
//! - 代次号是 mux 自己的历史：`++_generationCounter`（`:388`），从 1 开始，
//!   断线与关闭只清 `_generation`（`:263`/`:430`）而保留计数（`:168` 的
//!   `lastReadyGenerationNumber`）。
//! - 新实例另起一份历史，从 0 开始（`_generationCounter = 0`，`mux.dart:131`）。
//! - 代次身份由「尝试 + 代次号」决定，**不是** wire 上的 `clientId`：
//!   同一 clientId 出现在下一条链路仍是新代次。
//!
//! 代次账本核心是 [`GenerationLedger`]：`ReadyHandshake` 与 FFI 桥
//! （`mux_ready_bridge.rs`）共用同一结构，因此两条路径的代次序列一致。
//!
//! # 接入点（Dart 侧）
//!
//! 1. `_connectOnce` 拿到 link 之后（`mux.dart:314` 起）调用
//!    [`ReadyHandshake::begin_attempt`]，参数是调用方自己单调递增的尝试标识；
//!    之后仍照旧发 `$events` open 与 ready 计时器。
//! 2. `_onEventsFrame` 里 `_generation == null` 的分支（`:378-403`）先由 Dart
//!    把 parse 结果分类成 [`EventsHead`]，再调
//!    [`ReadyHandshake::accept_head`]。拿到 `Accepted` 后必须保持原发布顺序：
//!    取消 ready 计时器 → `_attempt = 0`/`_everConnected = true`/清 `_pendingRequests`
//!    → 完成并清空 `_readyWaiters` → 冲刷 `_pendingOpens`（`_sendOpen`）→
//!    `_generations.add` → `_publishHostEvent(ready)`（`:384-402`）。本模块只
//!    给出代次，不替调用方排序。
//! 3. 断线/`_handleLoss`（`:426-446`）调 [`ReadyHandshake::link_lost`]；
//!    关闭（`:245-272`）调 [`ReadyHandshake::close`]。
//!
//! # 未覆盖（仍在 Dart 侧）
//!
//! - socket、ready 超时计时器、重连退避、`_connecting` 去重（`mux.dart:282-341`）。
//! - `_readyWaiters` / `_pendingOpens` / `_pendingRequests` / `_generations` /
//!   `_hostEvents` / `_hostReceipts` 的排队与发布。
//! - `HostEvent` 解析与 `HostReadyEvent` 判定（Dart 负责归成 [`EventsHead`]）。
//! - 协议失败后的 `link.close(4002, ..)`（`:422`）与 `$events ended` 分支（`:362-376`）。
//! - `generation` getter 与 `DshConnectionState` 状态机、trace/JSON 编解码。

#![forbid(unsafe_code)]

/// 一次连接尝试的标识：一条链路的生命周期。
///
/// 由 Dart 单调递增提供（每开一条新链路 +1）。本模块不做时间或 UUID 生成。
pub type Attempt = u64;

/// 一次就绪代次：某条链路的 `$events` 首项是 ready 之后才存在。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Generation {
    /// 本 mux 接受的第几个 ready，从 1 开始（Dart 的 `++_generationCounter`）。
    pub number: u64,
    /// 该代次的 wire clientId。同一 clientId 在不同链路上不是同一身份，
    /// 身份看 `number`（与产生它的尝试）。
    pub client_id: String,
    pub home: String,
}

/// 当前尝试 `$events` 流首项的解析分类；Dart 负责从帧里得出它。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EventsHead {
    /// 已解析的 `HostReadyEvent`（`mux.dart:378-379`）。
    Ready { client_id: String, home: String },
    /// 任何其它首项：非 ready 的 host event，或解析失败。
    NotReady,
}

/// [`ReadyHandshake::accept_head`] 的结果。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReadyOutcome {
    /// 接受：产生新代次，`last` 已 +1 且 `current` 已置位。
    Accepted(Generation),
    /// 首项不是 ready：不产生代次（Dart 在这里走 `_protocolFailure`）。
    IllegalHead,
    /// 该尝试的首项名额已被消费：重复 ready、或首项已被判为非法后的迟到项。
    NotFirstItem,
    /// 不是当前尝试：旧链路/旧尝试的帧，忽略。
    StaleAttempt,
    /// 已经关闭：忽略。
    Closed,
}

/// 已接受 ready 的代次账本：当前代次 + 历史计数。
///
/// 这是「接受即增号、清空只清当前」的最小核心，被 [`ReadyHandshake`] 与
/// FFI 桥（`mux_ready_bridge.rs`）共用：两条路径产出的代次序列必须一致。
/// 它不关心尝试、首项名额或关闭——那些判定由调用方（[`ReadyHandshake`]）
/// 先行完成，只有确认接受的 ready 才进入 [`GenerationLedger::accept`]。
#[derive(Debug, Default)]
pub struct GenerationLedger {
    /// 当前代次；清空后为 `None`，只在链路活着时有效。
    current: Option<Generation>,
    /// 已接受过多少个 ready，从 0 开始（Dart `_generationCounter`）。
    last: u64,
}

impl GenerationLedger {
    /// 空账本：无当前代次，历史从 0 开始。
    pub const fn new() -> Self {
        Self {
            current: None,
            last: 0,
        }
    }

    /// 接受一代：代次号 +1，返回并成为当前代次
    /// （Dart 的 `++_last` 加 `_current = MuxGeneration(...)`）。
    pub fn accept(&mut self, client_id: String, home: String) -> Generation {
        self.last += 1;
        let generation = Generation {
            number: self.last,
            client_id,
            home,
        };
        self.current = Some(generation.clone());
        generation
    }

    /// 清当前代次，保留历史代次号（Dart 的 `clear`）。
    pub fn clear(&mut self) {
        self.current = None;
    }

    /// 当前代次；清空后为 `None`。
    pub fn current(&self) -> Option<&Generation> {
        self.current.as_ref()
    }

    /// 已接受的 ready 个数。
    pub fn last_number(&self) -> u64 {
        self.last
    }
}

/// ready 握手状态：当前尝试、当前尝试是否仍在等首项、代次账本与关闭标记。
#[derive(Debug)]
pub struct ReadyHandshake {
    /// 当前尝试标识；`None` 表示还没开过链路。
    attempt: Option<Attempt>,
    /// 当前尝试的 `$events` 首项是否还没被消费。
    awaiting_head: bool,
    /// 当前代次与历史计数。
    ledger: GenerationLedger,
    closed: bool,
}

impl ReadyHandshake {
    /// 新实例：无尝试、无当前代次，历史从 0 开始。
    pub fn new() -> Self {
        Self {
            attempt: None,
            awaiting_head: false,
            ledger: GenerationLedger::new(),
            closed: false,
        }
    }

    /// 一条新链路开始：登记尝试标识并进入「等待 `$events` 首项」。
    ///
    /// 新尝试意味着上一条链路已经不在，因此同步清掉 `current`（保留 `last`）。
    /// 关闭后、或标识不大于已登记的尝试（迟到的旧尝试）时不生效并返回 `false`。
    pub fn begin_attempt(&mut self, attempt: Attempt) -> bool {
        if self.closed {
            return false;
        }
        if let Some(recorded) = self.attempt {
            if attempt <= recorded {
                return false;
            }
        }
        self.attempt = Some(attempt);
        self.awaiting_head = true;
        self.ledger.clear();
        true
    }

    /// 链路丢失/断线：同步清 `current`，保留 `last` 与尝试标识。
    ///
    /// 只对当前尝试生效，旧尝试迟到的 loss 不得影响新链路，返回是否生效。
    /// 生效后该尝试的首项名额也关闭，此后同一尝试的迟到帧一律被拒
    /// （`NotFirstItem`），不可能再生出一代。
    pub fn link_lost(&mut self, attempt: Attempt) -> bool {
        if self.closed || Some(attempt) != self.attempt {
            return false;
        }
        self.ledger.clear();
        self.awaiting_head = false;
        true
    }

    /// 当前尝试 `$events` 流的首项（Dart `mux.dart:378-403` 的 `_generation == null` 分支）。
    ///
    /// 只在该尝试仍在等首项时消费首项名额：
    ///
    /// - 首项是 ready → 代次号 +1 并成为 `current`，返回 [`ReadyOutcome::Accepted`]；
    /// - 首项不是 ready → 不增号、不置 `current`，返回 [`ReadyOutcome::IllegalHead`]；
    /// - 首项名额已用掉（重复 ready / 非法首项之后）→ [`ReadyOutcome::NotFirstItem`]；
    /// - 尝试不匹配 → [`ReadyOutcome::StaleAttempt`]；已关闭 → [`ReadyOutcome::Closed`]。
    ///
    /// 返回 `Accepted` 的一方负责按 Dart 原顺序发布（见模块文档「接入点」）。
    pub fn accept_head(&mut self, attempt: Attempt, head: EventsHead) -> ReadyOutcome {
        if self.closed {
            return ReadyOutcome::Closed;
        }
        if Some(attempt) != self.attempt {
            return ReadyOutcome::StaleAttempt;
        }
        if !self.awaiting_head {
            return ReadyOutcome::NotFirstItem;
        }
        self.awaiting_head = false;
        match head {
            EventsHead::NotReady => ReadyOutcome::IllegalHead,
            EventsHead::Ready { client_id, home } => {
                let generation = self.ledger.accept(client_id, home);
                ReadyOutcome::Accepted(generation)
            }
        }
    }

    /// 关闭：同步清 `current`、保留 `last`；此后所有输入被忽略（可重复调用）。
    pub fn close(&mut self) {
        self.closed = true;
        self.ledger.clear();
        self.awaiting_head = false;
    }

    /// 当前代次（Dart `generation`，`mux.dart:161`）；断线/关闭后为 `None`。
    pub fn current(&self) -> Option<&Generation> {
        self.ledger.current()
    }

    /// 已接受的 ready 个数（Dart `lastReadyGenerationNumber`，`mux.dart:168`）。
    pub fn last_number(&self) -> u64 {
        self.ledger.last_number()
    }

    /// 当前尝试标识。
    pub fn attempt(&self) -> Option<Attempt> {
        self.attempt
    }

    /// 是否已经关闭。
    pub fn is_closed(&self) -> bool {
        self.closed
    }
}

impl Default for ReadyHandshake {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::{EventsHead, ReadyHandshake, ReadyOutcome};

    fn ready(client_id: &str) -> EventsHead {
        EventsHead::Ready {
            client_id: client_id.to_owned(),
            home: "/home/dsh".to_owned(),
        }
    }

    fn accepted(outcome: ReadyOutcome) -> u64 {
        match outcome {
            ReadyOutcome::Accepted(generation) => generation.number,
            other => panic!("期望 Accepted，实际 {other:?}"),
        }
    }

    #[test]
    fn new_instance_has_no_generation_and_history_zero() {
        let handshake = ReadyHandshake::new();
        assert!(handshake.current().is_none());
        assert_eq!(handshake.last_number(), 0);
        assert_eq!(handshake.attempt(), None);
        assert!(!handshake.is_closed());
    }

    #[test]
    fn first_ready_item_creates_generation_one() {
        let mut handshake = ReadyHandshake::new();
        assert!(handshake.begin_attempt(1));
        assert!(handshake.current().is_none());

        let outcome = handshake.accept_head(1, ready("c1"));
        assert_eq!(accepted(outcome), 1);
        let current = handshake.current().expect("应已就绪");
        assert_eq!(current.number, 1);
        assert_eq!(current.client_id, "c1");
        assert_eq!(current.home, "/home/dsh");
        assert_eq!(handshake.last_number(), 1);
    }

    #[test]
    fn non_ready_first_item_is_illegal_and_never_creates_generation() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);

        assert_eq!(
            handshake.accept_head(1, EventsHead::NotReady),
            ReadyOutcome::IllegalHead
        );
        assert!(handshake.current().is_none());
        assert_eq!(handshake.last_number(), 0);

        // 首项名额已消费：之后来的 ready 也不再增号（Dart 已判定协议失败）。
        assert_eq!(
            handshake.accept_head(1, ready("c1")),
            ReadyOutcome::NotFirstItem
        );
        assert!(handshake.current().is_none());
        assert_eq!(handshake.last_number(), 0);
    }

    #[test]
    fn duplicate_ready_on_same_attempt_does_not_increase() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        assert_eq!(accepted(handshake.accept_head(1, ready("c1"))), 1);

        assert_eq!(
            handshake.accept_head(1, ready("c1")),
            ReadyOutcome::NotFirstItem
        );
        assert_eq!(
            handshake.accept_head(1, ready("c2")),
            ReadyOutcome::NotFirstItem
        );
        assert_eq!(handshake.last_number(), 1);
        assert_eq!(handshake.current().unwrap().client_id, "c1");
    }

    #[test]
    fn stale_attempt_frames_are_ignored() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        assert_eq!(accepted(handshake.accept_head(1, ready("old"))), 1);

        // 新链路：旧尝试的帧、loss 都不能动新状态。
        assert!(handshake.begin_attempt(2));
        assert!(handshake.current().is_none());
        assert_eq!(
            handshake.accept_head(1, ready("old")),
            ReadyOutcome::StaleAttempt
        );
        assert!(!handshake.link_lost(1));
        assert_eq!(handshake.attempt(), Some(2));

        assert_eq!(accepted(handshake.accept_head(2, ready("new"))), 2);
        assert_eq!(handshake.current().unwrap().client_id, "new");
        assert_eq!(handshake.last_number(), 2);
    }

    #[test]
    fn old_attempt_loss_does_not_clear_current_generation() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        handshake.accept_head(1, ready("c1"));
        assert!(handshake.begin_attempt(2));
        handshake.accept_head(2, ready("c2"));

        // 旧尝试迟到的断线通知不得清掉当前代次。
        assert!(!handshake.link_lost(1));
        assert_eq!(handshake.current().unwrap().number, 2);
        // 当前尝试断线：同步清 current、保留 last。
        assert!(handshake.link_lost(2));
        assert!(handshake.current().is_none());
        assert_eq!(handshake.last_number(), 2);
    }

    #[test]
    fn same_client_id_on_new_link_is_a_new_generation() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        let first = match handshake.accept_head(1, ready("same")) {
            ReadyOutcome::Accepted(generation) => generation,
            other => panic!("期望 Accepted，实际 {other:?}"),
        };
        assert_eq!(first.number, 1);
        assert_eq!(first.client_id, "same");
        assert!(handshake.link_lost(1));

        // wire clientId 相同不构成同一身份：新链路仍是新代次。
        handshake.begin_attempt(2);
        let second = match handshake.accept_head(2, ready("same")) {
            ReadyOutcome::Accepted(generation) => generation,
            other => panic!("期望 Accepted，实际 {other:?}"),
        };
        assert_eq!(second.client_id, "same");
        assert_eq!(second.number, 2);
        assert_ne!(second.number, first.number);
    }

    #[test]
    fn loss_then_new_attempt_restarts_handshake() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        handshake.accept_head(1, ready("c1"));
        assert!(handshake.link_lost(1));

        // 同一尝试上后续到达的 ready 不能再生一代（已过 loss）。
        assert_eq!(
            handshake.accept_head(1, ready("c1")),
            ReadyOutcome::NotFirstItem
        );
        assert_eq!(handshake.last_number(), 1);
        assert!(handshake.current().is_none());

        // 新的尝试重新等待首项，代次继续递增而不回到 1。
        assert!(handshake.begin_attempt(2));
        assert_eq!(accepted(handshake.accept_head(2, ready("c1"))), 2);
        assert_eq!(handshake.current().unwrap().number, 2);
        assert_eq!(handshake.last_number(), 2);
    }

    #[test]
    fn begin_attempt_rejects_stale_or_duplicate_ids() {
        let mut handshake = ReadyHandshake::new();
        assert!(handshake.begin_attempt(5));
        assert!(!handshake.begin_attempt(5));
        assert!(!handshake.begin_attempt(4));
        assert_eq!(handshake.attempt(), Some(5));
    }

    #[test]
    fn close_clears_current_and_keeps_last() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        handshake.accept_head(1, ready("c1"));
        assert_eq!(handshake.last_number(), 1);

        handshake.close();
        assert!(handshake.is_closed());
        assert!(handshake.current().is_none());
        assert_eq!(handshake.last_number(), 1);

        // 关闭后所有输入被忽略，不产生新代次也不改历史。
        assert_eq!(
            handshake.accept_head(1, ready("c1")),
            ReadyOutcome::Closed
        );
        assert_eq!(
            handshake.accept_head(2, ready("c2")),
            ReadyOutcome::Closed
        );
        assert!(!handshake.begin_attempt(2));
        assert!(!handshake.link_lost(1));
        assert_eq!(handshake.attempt(), Some(1));
        assert_eq!(handshake.last_number(), 1);

        // 幂等。
        handshake.close();
        assert!(handshake.is_closed());
        assert_eq!(handshake.last_number(), 1);
    }

    #[test]
    fn close_before_ready_also_settles_history() {
        let mut handshake = ReadyHandshake::new();
        handshake.begin_attempt(1);
        handshake.close();
        assert!(handshake.current().is_none());
        assert_eq!(handshake.last_number(), 0);
        assert_eq!(
            handshake.accept_head(1, ready("c1")),
            ReadyOutcome::Closed
        );
    }

    #[test]
    fn new_handshake_after_close_does_not_inherit_history() {
        let mut first = ReadyHandshake::new();
        first.begin_attempt(1);
        first.accept_head(1, ready("c1"));
        first.close();

        // 一个全新的实例是另一份历史，从 0 开始。
        let fresh = ReadyHandshake::default();
        assert_eq!(fresh.last_number(), 0);
        assert!(fresh.current().is_none());
        assert_eq!(first.last_number(), 1);
    }
}
