//! Mux 逻辑流的生命周期状态核心：纯状态、纯动作。
//!
//! 对应 `packages/dsh_client/lib/src/mux.dart` 里 `DshMux` 的流表与
//! `MuxStream`（`mux.dart:549-644`）。本模块只回答「此刻该发什么帧」，不持有
//! socket、不监听、不重连、不做 ready 握手、不解析 JSON：调用方拿到
//! [`Action`] 后自己落到 wire 上。
//!
//! ```text
//! client -> host  open / item / end / cancel
//! host -> client  item / end / error
//! ```
//!
//! 语义照搬 Dart 实现：
//!
//! - `open`：链路活着就立刻产出一个 [`Action::Open`]（对应 `_sendOpen`，
//!   `mux.dart:524-531`；open 帧先于该流排队的上行帧）；链路没活则登记为
//!   「预发」流（Dart 的 `_pendingOpens`，`mux.dart:278`），不产生任何帧。
//! - `send` / `end_uplink`：未打开时只入队，等 open 后按序冲刷
//!   （`_flushUplink`，`mux.dart:607-619`）。
//! - `cancel`：Dart 在 `isClosed` 早退、并从 `_streams`/`_pendingOpens` 移除，
//!   所以对同一流重复取消、或对已终结的流取消失败都是空动作
//!   （`mux.dart:593-605`）。移除后流就不在表里，因此「已发且链路仍活」的
//!   取消恰好产出一个 [`Action::Cancel`]，预发流取消产出 0 帧（`mux.dart:599`
//!   的 `_opened` 判断），已发但链路已死的流在 loss 时已经失败。
//! - `end_uplink` 只是半关闭上行：添加 `end` 帧，流的终态不变，下行
//!   `item`/`end`/`error` 照收（`mux.dart:586-590`）。
//! - 下行 `end`/`error`：流终结并移除，各自产出 [`Action::DownEnd`] /
//!   [`Action::Failed`]，此后再来的帧被丢弃（`_deliver`，`mux.dart:621-636`）。
//! - `link_lost`：已发的流各失败一次（[`Action::Failed`]）并移除，**不重发**，
//!   失败顺序是已发流的 open 插入序（Dart 的 `_streams` 是插入序 Map，
//!   `_handleLoss` 按插入序 fail，`mux.dart:479-483`，与 streamId 字典序无关）；
//!   预发流保留，等下一次 `link_live` 才 open（`_handleLoss` 不动
//!   `_pendingOpens`，见 `mux.dart:472-492`；重连后的 open 在 `mux.dart:441-445`）。
//!
//! 流的 id 由调用方生成（生产接线里是 uuid v4，与本模块无关）；本模块不做
//! 唯一性校验，重复 id 属于调用方 bug——重复 `open` 覆盖前一条流。
//!
//! 不在本模块：真实 socket、异步 I/O、ready 全局握手与代次、通知、重连退避、
//! transport、`supportsUplink`（carrier 能力）、Dart 公开 API、JSON wire 编解码。

#![forbid(unsafe_code)]

use std::collections::{HashMap, VecDeque};

/// 一段错误，对应下行 `error` 帧的 `code`/`message`（`details` 不在本轮）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamError {
    pub code: String,
    pub message: String,
}

impl StreamError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

/// 对已终结/不存在流的写操作被拒绝（Dart 侧是 `StateError`，`mux.dart:580`）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MuxError {
    Closed,
}

impl std::fmt::Display for MuxError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Closed => f.write_str("mux stream is closed"),
        }
    }
}

impl std::error::Error for MuxError {}

/// 从 Host 收到的下行帧。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DownFrame<V> {
    /// `{"type":"item","streamId":..,"value":..}`
    Item(V),
    /// `{"type":"end","streamId":..}`
    End,
    /// `{"type":"error","streamId":..,"error":{..}}`
    Error(StreamError),
}

/// 交给调用方的动作；调用方负责把 `stream` 作为 `streamId` 落到 wire 上。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action<V> {
    /// `open` 帧。对该流的上行帧而言永远排在最前。
    Open { stream: String, endpoint: String },
    /// 上行 `item` 帧。
    UplinkItem { stream: String, value: V },
    /// 上行 `end` 帧（半关闭上行）。
    UplinkEnd { stream: String },
    /// `cancel` 帧：仅已发且链路仍活时产出，每条流最多一次。
    Cancel { stream: String },
    /// 下行 `item`：把值交给消费方。
    DownItem { stream: String, value: V },
    /// 下行 `end`：流正常完成。
    DownEnd { stream: String },
    /// 下行 `error`，或链路丢失导致的失败；每条流最多一次。
    Failed { stream: String, error: StreamError },
}

/// 排队中的上行帧。
#[derive(Debug)]
enum Uplink<V> {
    Item(V),
    End,
}

struct Stream<V> {
    endpoint: String,
    /// `open` 帧已产出（Dart 的 `_opened`）。
    opened: bool,
    uplink: VecDeque<Uplink<V>>,
}

impl<V> Stream<V> {
    fn new(endpoint: &str) -> Self {
        Self {
            endpoint: endpoint.to_owned(),
            opened: false,
            uplink: VecDeque::new(),
        }
    }

    /// 排队的上行帧变成动作。未打开或链路不活着时原样保留
    /// （`_flushUplink`，`mux.dart:607-619`）。
    fn flush(&mut self, id: &str, live: bool) -> Vec<Action<V>> {
        if !self.opened || !live {
            return Vec::new();
        }
        let queued = std::mem::take(&mut self.uplink);
        queued
            .into_iter()
            .map(|frame| match frame {
                Uplink::Item(value) => Action::UplinkItem {
                    stream: id.to_owned(),
                    value,
                },
                Uplink::End => Action::UplinkEnd {
                    stream: id.to_owned(),
                },
            })
            .collect()
    }
}

/// 一个物理链路生命周期内的流表。
pub struct Mux<V> {
    /// 已发流与预发流。
    streams: HashMap<String, Stream<V>>,
    /// 预发流 id，按 `open` 入队先后（Dart 的 `_pendingOpens` 是插入序集合，
    /// `link_live` 时按这个顺序 open）。
    pending: Vec<String>,
    /// 已发流的 open 顺序（Dart `_streams` 的插入序）：流首次变 opened 时置入
    /// （`open` 的 live 分支 / `link_live` 冲刷预发流），在 `finish` / `cancel` /
    /// `link_lost` 移除该流时清除。不变式：`order` 中每个 id 都指向 `streams`
    /// 里 `opened == true` 的流。`link_lost` 按 它决定失败顺序。
    order: Vec<String>,
    /// 当前是否有可发帧的活链路（Dart 的 `_state == connected` / `_isLive`）。
    link_live: bool,
}

impl<V> Mux<V> {
    pub fn new() -> Self {
        Self {
            streams: HashMap::new(),
            pending: Vec::new(),
            order: Vec::new(),
            link_live: false,
        }
    }

    /// 是否存在该流（已发或预发）。
    pub fn contains(&self, id: &str) -> bool {
        self.streams.contains_key(id)
    }

    /// 预发流数量（尚未 `open` 到 wire 的排队流）。
    pub fn pending_len(&self) -> usize {
        self.pending.len()
    }

    /// 新链路 ready 后调用一次：按入队顺序 open 所有预发流，并冲刷各自排队的
    /// 上行。无预发流时返回空动作。
    pub fn link_live(&mut self) -> Vec<Action<V>> {
        self.link_live = true;
        let mut out = Vec::new();
        for id in std::mem::take(&mut self.pending) {
            let Some(stream) = self.streams.get_mut(&id) else {
                continue;
            };
            stream.opened = true;
            // 预发流此刻首次变 opened，进入已发顺序表。
            self.order.push(id.clone());
            out.push(Action::Open {
                stream: id.clone(),
                endpoint: stream.endpoint.clone(),
            });
            let flushed = stream.flush(&id, true);
            out.extend(flushed);
        }
        out
    }

    /// 链路丢失：已发的流按 open 插入序各失败一次并移除（不重发）；预发流
    /// 留下一条链路的机会。`error` 由调用方给出（断线/关闭/协议失败）。
    pub fn link_lost(&mut self, error: StreamError) -> Vec<Action<V>> {
        self.link_live = false;
        let mut out = Vec::new();
        // Dart 的 `_streams` 是插入序 Map：`_handleLoss` 按已发流的 open 顺序
        // 失败（`mux.dart:479-483`），不是 streamId 字典序。
        for id in std::mem::take(&mut self.order) {
            if self.streams.contains_key(&id) {
                out.push(Action::Failed {
                    stream: id,
                    error: error.clone(),
                });
            }
        }
        self.streams.retain(|_, stream| !stream.opened);
        out
    }

    /// 打开一条流。链路活着时立刻产出 [`Action::Open`]，否则登记为预发流。
    pub fn open(&mut self, id: &str, endpoint: &str) -> Vec<Action<V>> {
        let live = self.link_live;
        let mut stream = Stream::new(endpoint);
        let mut out = Vec::new();
        if live {
            stream.opened = true;
            // Dart 的 Map 对已存在的键赋值不改变其插入位置：重复 open 只覆盖
            // 值，不重排顺序。
            if !self.order.iter().any(|seen| seen == id) {
                self.order.push(id.to_owned());
            }
            out.push(Action::Open {
                stream: id.to_owned(),
                endpoint: stream.endpoint.clone(),
            });
        } else {
            self.pending.push(id.to_owned());
        }
        self.streams.insert(id.to_owned(), stream);
        out
    }

    /// 上行入队一个 item；已发且链路活着时立即产出帧，否则排队到 open。
    /// 流不存在（已终结/已移除）返回 [`MuxError::Closed`]。
    pub fn send(&mut self, id: &str, value: V) -> Result<Vec<Action<V>>, MuxError> {
        let live = self.link_live;
        let Some(stream) = self.streams.get_mut(id) else {
            return Err(MuxError::Closed);
        };
        stream.uplink.push_back(Uplink::Item(value));
        Ok(stream.flush(id, live))
    }

    /// 半关闭上行。流仍未终结，下行照收。未知流是空动作。
    pub fn end_uplink(&mut self, id: &str) -> Vec<Action<V>> {
        let live = self.link_live;
        let Some(stream) = self.streams.get_mut(id) else {
            return Vec::new();
        };
        stream.uplink.push_back(Uplink::End);
        stream.flush(id, live)
    }

    /// 取消：预发流不产生帧且不再 open；已发流仅在链路仍活时产出一个
    /// [`Action::Cancel`]；未知/已终结流是空动作。
    pub fn cancel(&mut self, id: &str) -> Vec<Action<V>> {
        let live = self.link_live;
        let Some(stream) = self.streams.remove(id) else {
            return Vec::new();
        };
        self.pending.retain(|pending| pending != id);
        self.order.retain(|seen| seen != id);
        if stream.opened && live {
            vec![Action::Cancel {
                stream: id.to_owned(),
            }]
        } else {
            Vec::new()
        }
    }

    /// 下行帧。`end`/`error` 终结并移除流；未知流上的帧被丢弃。
    pub fn receive(&mut self, id: &str, frame: DownFrame<V>) -> Vec<Action<V>> {
        if !self.streams.contains_key(id) {
            return Vec::new();
        }
        match frame {
            DownFrame::Item(value) => vec![Action::DownItem {
                stream: id.to_owned(),
                value,
            }],
            DownFrame::End => {
                self.finish(id);
                vec![Action::DownEnd {
                    stream: id.to_owned(),
                }]
            }
            DownFrame::Error(error) => {
                self.finish(id);
                vec![Action::Failed {
                    stream: id.to_owned(),
                    error,
                }]
            }
        }
    }

    /// 移除并注销一条流，保持 `pending ⊆ streams` 与 `order ⊆ streams` 的约束。
    fn finish(&mut self, id: &str) {
        self.streams.remove(id);
        self.pending.retain(|pending| pending != id);
        self.order.retain(|seen| seen != id);
    }
}

impl<V> Default for Mux<V> {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    //! 定向测试：Mux 流的启动、上下行、取消与断线释放。
    //!
    //! 参照 `packages/dsh_client/lib/src/mux.dart:271-283, 472-492, 524-531,
    //! 549-644` 与同包的 `test/mux_pending_order_test.dart` /
    //! `test/carrier_test.dart:174-199`。

    use super::{Action, DownFrame, Mux, MuxError, StreamError};

    fn fail(code: &str) -> StreamError {
        StreamError::new(code, "lost")
    }

    fn ids<A>(actions: &[Action<A>]) -> Vec<String> {
        actions
            .iter()
            .map(|action| match action {
                Action::Open { stream, .. }
                | Action::UplinkItem { stream, .. }
                | Action::UplinkEnd { stream }
                | Action::Cancel { stream }
                | Action::DownItem { stream, .. }
                | Action::DownEnd { stream }
                | Action::Failed { stream, .. } => stream.clone(),
            })
            .collect()
    }

    #[test]
    fn open_before_link_is_pending_and_sends_nothing() {
        let mut mux: Mux<i32> = Mux::new();
        assert!(mux.open("s1", "session/follow").is_empty());
        assert!(mux.contains("s1"));
        assert_eq!(mux.pending_len(), 1);
        // 预发状态没有链路，上行只入队不产帧（`_flushUplink` 的 `_opened` 判断）。
        assert!(mux.end_uplink("s1").is_empty());
    }

    #[test]
    fn pending_opens_flush_in_call_order_on_link_live() {
        let mut mux: Mux<i32> = Mux::new();
        for id in ["a", "b", "c"] {
            assert!(mux.open(id, "session/follow").is_empty());
        }
        let actions = mux.link_live();
        assert_eq!(
            actions,
            vec![
                Action::Open {
                    stream: "a".to_owned(),
                    endpoint: "session/follow".to_owned()
                },
                Action::Open {
                    stream: "b".to_owned(),
                    endpoint: "session/follow".to_owned()
                },
                Action::Open {
                    stream: "c".to_owned(),
                    endpoint: "session/follow".to_owned()
                },
            ]
        );
        assert_eq!(mux.pending_len(), 0);
        // 已发的流直接 open，不再排队。
        assert_eq!(
            mux.open("d", "session/follow"),
            vec![Action::Open {
                stream: "d".to_owned(),
                endpoint: "session/follow".to_owned()
            }]
        );
        assert_eq!(mux.pending_len(), 0);
    }

    #[test]
    fn queued_uplink_flushes_after_open_in_order() {
        let mut mux: Mux<i32> = Mux::new();
        mux.open("s1", "userQuestions/attachWait");
        assert!(mux.send("s1", 1).unwrap().is_empty());
        assert!(mux.send("s1", 2).unwrap().is_empty());
        assert!(mux.end_uplink("s1").is_empty());

        let actions = mux.link_live();
        assert_eq!(
            actions,
            vec![
                Action::Open {
                    stream: "s1".to_owned(),
                    endpoint: "userQuestions/attachWait".to_owned()
                },
                Action::UplinkItem {
                    stream: "s1".to_owned(),
                    value: 1
                },
                Action::UplinkItem {
                    stream: "s1".to_owned(),
                    value: 2
                },
                Action::UplinkEnd {
                    stream: "s1".to_owned()
                },
            ]
        );
        // 队列已冲空，此时链路活着，再 half-close 会立即产生帧。
        assert_eq!(
            mux.end_uplink("s1"),
            vec![Action::UplinkEnd {
                stream: "s1".to_owned()
            }]
        );
    }

    #[test]
    fn live_open_sends_frame_before_immediate_uplink() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        assert_eq!(
            mux.open("s1", "terminal/attach"),
            vec![Action::Open {
                stream: "s1".to_owned(),
                endpoint: "terminal/attach".to_owned()
            }]
        );
        assert_eq!(
            mux.send("s1", 7).unwrap(),
            vec![Action::UplinkItem {
                stream: "s1".to_owned(),
                value: 7
            }]
        );
        assert_eq!(
            mux.end_uplink("s1"),
            vec![Action::UplinkEnd {
                stream: "s1".to_owned()
            }]
        );
    }

    #[test]
    fn end_uplink_keeps_downlink_open() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        mux.open("s1", "terminal/attach");
        mux.end_uplink("s1");
        // 上行半关闭后下行照收（`mux.dart:586-590` 不改 `_terminal`）。
        assert_eq!(
            mux.receive("s1", DownFrame::Item(10)),
            vec![Action::DownItem {
                stream: "s1".to_owned(),
                value: 10
            }]
        );
        assert_eq!(
            mux.receive("s1", DownFrame::Item(11)),
            vec![Action::DownItem {
                stream: "s1".to_owned(),
                value: 11
            }]
        );
        assert_eq!(
            mux.receive("s1", DownFrame::End),
            vec![Action::DownEnd {
                stream: "s1".to_owned()
            }]
        );
    }

    #[test]
    fn cancel_after_open_sends_exactly_one_frame() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        mux.open("s1", "session/follow");
        assert_eq!(
            mux.cancel("s1"),
            vec![Action::Cancel {
                stream: "s1".to_owned()
            }]
        );
        // 第二条 cancel 是空动作（`isClosed` 早退 + 已从表移除）。
        assert!(mux.cancel("s1").is_empty());
        assert!(!mux.contains("s1"));
    }

    #[test]
    fn cancel_before_open_produces_no_frame_and_never_opens() {
        let mut mux: Mux<i32> = Mux::new();
        mux.open("s1", "session/follow");
        mux.open("s2", "session/follow");
        assert!(mux.cancel("s1").is_empty());
        assert_eq!(mux.pending_len(), 1);
        let actions = mux.link_live();
        assert_eq!(
            actions,
            vec![Action::Open {
                stream: "s2".to_owned(),
                endpoint: "session/follow".to_owned()
            }]
        );
        // 已取消的流不再接受上行/下行。
        assert_eq!(mux.send("s1", 1), Err(MuxError::Closed));
        assert!(mux.receive("s1", DownFrame::Item(1)).is_empty());
    }

    #[test]
    fn cancelling_the_middle_pending_flow_keeps_neighbour_order() {
        let mut mux: Mux<i32> = Mux::new();
        for id in ["a", "b", "c", "d"] {
            mux.open(id, "session/follow");
        }
        assert!(mux.cancel("b").is_empty());
        assert!(mux.cancel("b").is_empty());
        mux.open("tail", "session/follow");
        assert_eq!(ids(&mux.link_live()), ["a", "c", "d", "tail"]);
    }

    #[test]
    fn cancel_on_unknown_or_finished_flow_is_empty() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        assert!(mux.cancel("nope").is_empty());
        mux.open("s1", "session/follow");
        mux.receive("s1", DownFrame::End);
        // Host 已经结束的流：取消不补发帧（`mux.dart:593-598`）。
        assert!(mux.cancel("s1").is_empty());
    }

    #[test]
    fn downlink_end_and_error_finish_the_flow_once() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        mux.open("ok", "session/follow");
        assert_eq!(
            mux.receive("ok", DownFrame::End),
            vec![Action::DownEnd {
                stream: "ok".to_owned()
            }]
        );
        // 终结后再来的帧被丢弃（`_deliver` 的 `isClosed` 早退）。
        assert!(mux.receive("ok", DownFrame::End).is_empty());
        assert!(mux.receive("ok", DownFrame::Item(1)).is_empty());
        assert_eq!(mux.send("ok", 1), Err(MuxError::Closed));

        mux.open("bad", "session/follow");
        let error = StreamError::new("E_BROKEN", "boom");
        assert_eq!(
            mux.receive("bad", DownFrame::Error(error.clone())),
            vec![Action::Failed {
                stream: "bad".to_owned(),
                error
            }]
        );
        assert!(mux.receive("bad", DownFrame::Item(2)).is_empty());
        assert!(!mux.contains("bad"));
    }

    #[test]
    fn link_lost_fails_open_flows_once_and_never_reopens_them() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        mux.open("a", "session/follow");
        mux.open("b", "terminal/attach");
        mux.send("a", 1).unwrap();

        let loss = fail("CARRIER_LOST");
        assert_eq!(
            mux.link_lost(loss.clone()),
            vec![
                Action::Failed {
                    stream: "a".to_owned(),
                    error: loss.clone()
                },
                Action::Failed {
                    stream: "b".to_owned(),
                    error: loss.clone()
                },
            ]
        );
        assert_eq!(mux.pending_len(), 0);
        // 新链路 ready：已发流不会被自动重发（Dart 只重开 `_pendingOpens`）。
        assert!(mux.link_live().is_empty());
        assert!(!mux.contains("a"));
        assert_eq!(mux.send("a", 2), Err(MuxError::Closed));
    }

    #[test]
    fn link_lost_fails_in_open_order_not_lexicographic() {
        // Dart 的 `_streams` 是插入序 Map：`_handleLoss` 按 open 的实际顺序失败
        // （`mux.dart:479-483`），与 streamId 字典序无关。这里的 id 逆字典序
        // open，失败顺序必须保持插入序。
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        for id in ["z-9", "a-1", "m-5"] {
            mux.open(id, "session/follow");
        }
        let loss = fail("CARRIER_LOST");
        assert_eq!(
            ids(&mux.link_lost(loss)),
            vec!["z-9".to_owned(), "a-1".to_owned(), "m-5".to_owned()]
        );
    }

    #[test]
    fn link_lost_keeps_pending_flows_for_the_next_link() {
        let mut mux: Mux<i32> = Mux::new();
        // 预发流：还没 open。
        mux.open("p1", "session/follow");
        mux.send("p1", 5).unwrap();
        assert!(mux.link_lost(fail("CARRIER_LOST")).is_empty());
        assert!(mux.contains("p1"));
        assert_eq!(mux.pending_len(), 1);

        // 新链路：预发流才 open，排队的上行随后冲刷。
        assert_eq!(
            mux.link_live(),
            vec![
                Action::Open {
                    stream: "p1".to_owned(),
                    endpoint: "session/follow".to_owned()
                },
                Action::UplinkItem {
                    stream: "p1".to_owned(),
                    value: 5
                },
            ]
        );

        // 已发流在下一次 loss 时失败。
        let loss = fail("CARRIER_LOST");
        assert_eq!(
            mux.link_lost(loss.clone()),
            vec![Action::Failed {
                stream: "p1".to_owned(),
                error: loss
            }]
        );
    }

    #[test]
    fn cancel_after_link_lost_sends_no_frame() {
        let mut mux: Mux<i32> = Mux::new();
        mux.link_live();
        mux.open("s1", "session/follow");
        mux.link_lost(fail("CARRIER_LOST"));
        // 已发且链路已死的流：loss 时已失败，取消不再补发 `cancel` 帧。
        assert!(mux.cancel("s1").is_empty());
        // 预发流在链路死时取消同样是空动作。
        mux.open("s2", "session/follow");
        assert!(mux.cancel("s2").is_empty());
        assert_eq!(mux.pending_len(), 0);
        assert!(mux.link_live().is_empty());
    }

    #[test]
    fn pending_order_matches_dart_regression_shape() {
        // 复刻 `mux_pending_order_test.dart`：12 条预发流里取消一批，
        // 剩余顺序不变，尾部新流排在最后，且不产生任何 cancel 帧。
        let mut mux: Mux<i32> = Mux::new();
        let all: Vec<String> = (0..12).map(|i| format!("s-{i}")).collect();
        for id in &all {
            mux.open(id, "session/follow");
        }
        for i in [3, 5, 7, 4, 6] {
            assert!(mux.cancel(&all[i]).is_empty());
            assert!(mux.cancel(&all[i]).is_empty());
        }
        mux.open("tail", "session/follow");

        let mut expected: Vec<String> = all
            .iter()
            .enumerate()
            .filter(|(i, _)| ![3, 5, 7, 4, 6].contains(i))
            .map(|(_, id)| id.clone())
            .collect();
        expected.push("tail".to_owned());

        let actions = mux.link_live();
        assert_eq!(ids(&actions), expected);
        assert!(actions
            .iter()
            .all(|action| matches!(action, Action::Open { .. })));
    }
}
