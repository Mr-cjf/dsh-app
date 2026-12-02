//! Mux ready 代次账本的 FFI 桥：Rust 是「已接受 ready 的代次」的唯一真值。
//!
//! Dart 侧只剩薄投影：`RustMuxReadyState`
//! （`app/lib/state/rust_mux_ready_state.dart:45-69`）缓存 `commit` 返回的
//! `MuxGeneration` 实例，计数与清空都转问这里。语义与 `MuxReadyState`
//! （`packages/dsh_client/lib/src/mux.dart:117-156`）一致：
//!
//! - `commit` = 一条新链路的首项 ready 被接受的成功路径：代次号 +1 并成为
//!   当前代次；重复 commit 持续递增，从 1 开始。
//! - `clear` = 断线/关闭只清当前代次（`mux.dart:312`、`:478`），历史代次号
//!   保留；clear 后当前为空，下一次 commit 继续递增而不回退。
//! - 不重放、不推断：只记录被提交的 ready。首项判定、尝试匹配与关闭仍在
//!   调用方（Dart mux 与 [`ReadyHandshake`](crate::mux_ready_generation::ReadyHandshake)）；
//!   这里没有尝试号，也就没有「迟到帧」问题。
//!
//! 代次账本核心复用 [`GenerationLedger`]，与
//! [`ReadyHandshake`](crate::mux_ready_generation::ReadyHandshake) 是同一结构，
//! 所以两条路径对同一序列产出相同代次号。
//!
//! # 注册状态
//!
//! 已由单一 writer 注册：`lib.rs` 同时登记 `mux_ready_generation` 与
//! `mux_ready_bridge`（后者依赖前者）。本文件的实现类型 `MuxReadyLedger` 只被
//! `api/mux_ready_api.rs` 的包装 `MuxReadyBridge` 委托；FFI 入口是 api 侧的
//! 包装类型，绑定由 FRB codegen 2.13.0 生成到
//! `app/lib/src/rust/api/mux_ready_api.dart`，不手改。
//!
//! 实现侧刻意不与 api 侧包装同名：FRB 2.13.0 的重名检查在 HIR flat 阶段按裸名
//! 聚合（`merge_duplicate_transformer`）并随机保留一个，`#[frb(ignore)]` 在
//! 该阶段不生效，改名是唯一可靠的去重方式。

#![forbid(unsafe_code)]

use crate::mux_ready_generation::GenerationLedger;

/// 一个 mux 的 ready 代次账本（实现真值，FFI 包装见 `api::mux_ready_api`）。
///
/// 每个实例属于一个 mux：实例之间不共享历史，新实例从 0 开始。
#[derive(Debug, Default)]
#[flutter_rust_bridge::frb(opaque)]
pub struct MuxReadyLedger {
    ledger: GenerationLedger,
}

impl MuxReadyLedger {
    /// 新账本：无当前代次，`last_number` 为 0。
    #[flutter_rust_bridge::frb(sync)]
    pub fn new() -> Self {
        Self {
            ledger: GenerationLedger::new(),
        }
    }

    /// 提交一次已接受的 ready，返回新的代次号（从 1 开始，单调递增）。
    ///
    /// 等价于「新尝试 + 首项是 ready」的成功路径：同步替换当前代次。
    #[flutter_rust_bridge::frb(sync)]
    pub fn commit(&mut self, client_id: String, home: String) -> u64 {
        self.ledger.accept(client_id, home).number
    }

    /// 断线/关闭：清当前代次，保留 `last_number`。
    #[flutter_rust_bridge::frb(sync)]
    pub fn clear(&mut self) {
        self.ledger.clear();
    }

    /// 已接受的 ready 个数：0 表示从未提交；`clear` 不回退。
    #[flutter_rust_bridge::frb(sync)]
    pub fn last_number(&self) -> u64 {
        self.ledger.last_number()
    }

    /// 当前是否有已提交且尚未清空的代次（只读诊断）。
    #[flutter_rust_bridge::frb(sync)]
    pub fn is_ready(&self) -> bool {
        self.ledger.current().is_some()
    }
}

#[cfg(test)]
mod tests {
    use super::MuxReadyLedger;
    use crate::mux_ready_generation::{EventsHead, ReadyHandshake, ReadyOutcome};

    fn ready(client_id: &str) -> EventsHead {
        EventsHead::Ready {
            client_id: client_id.to_owned(),
            home: "/home/dsh".to_owned(),
        }
    }

    /// [`MuxReadyLedger::commit`] 的等价握手路径：新尝试 + 首项 ready 被接受。
    fn commit_via_handshake(handshake: &mut ReadyHandshake, attempt: u64, client_id: &str) -> u64 {
        assert!(handshake.begin_attempt(attempt), "尝试 {attempt} 应被接受");
        match handshake.accept_head(attempt, ready(client_id)) {
            ReadyOutcome::Accepted(generation) => generation.number,
            other => panic!("期望 Accepted，实际 {other:?}"),
        }
    }

    #[test]
    fn new_bridge_starts_empty_at_zero() {
        let bridge = MuxReadyLedger::new();
        assert_eq!(bridge.last_number(), 0);
        assert!(!bridge.is_ready());
    }

    #[test]
    fn commit_increments_from_one() {
        let mut bridge = MuxReadyLedger::new();
        assert_eq!(bridge.commit("c1".to_owned(), "/home/dsh".to_owned()), 1);
        assert!(bridge.is_ready());
        assert_eq!(bridge.last_number(), 1);

        assert_eq!(bridge.commit("c2".to_owned(), "/home/dsh".to_owned()), 2);
        assert_eq!(bridge.last_number(), 2);
    }

    #[test]
    fn clear_keeps_last_number_and_empties_current() {
        let mut bridge = MuxReadyLedger::default();
        bridge.commit("c1".to_owned(), "/home/dsh".to_owned());

        bridge.clear();
        assert!(!bridge.is_ready());
        assert_eq!(bridge.last_number(), 1);
    }

    #[test]
    fn commit_after_clear_continues_monotonic() {
        let mut bridge = MuxReadyLedger::new();
        assert_eq!(bridge.commit("c1".to_owned(), "/home/dsh".to_owned()), 1);

        bridge.clear();
        assert_eq!(bridge.commit("c1".to_owned(), "/home/dsh".to_owned()), 2);
        assert!(bridge.is_ready());
        assert_eq!(bridge.last_number(), 2);
    }

    #[test]
    fn repeated_commits_and_clears_never_go_backwards() {
        let mut bridge = MuxReadyLedger::new();
        let mut previous = 0;

        for round in 1..=4u64 {
            let number = bridge.commit(format!("c{round}"), "/home/dsh".to_owned());
            assert_eq!(number, round);
            assert!(number > previous, "代次号必须严格递增");
            previous = number;

            if round % 2 == 1 {
                bridge.clear();
                assert!(!bridge.is_ready());
                assert_eq!(bridge.last_number(), round);
            }
        }

        assert_eq!(bridge.last_number(), 4);
        assert!(bridge.is_ready());
    }

    #[test]
    fn bridge_and_handshake_agree_on_the_same_sequence() {
        let mut bridge = MuxReadyLedger::new();
        let mut handshake = ReadyHandshake::new();

        let bridge_numbers = vec![
            bridge.commit("c1".to_owned(), "/home/dsh".to_owned()),
            {
                bridge.clear();
                bridge.commit("c1".to_owned(), "/home/dsh".to_owned())
            },
            {
                bridge.clear();
                bridge.commit("c2".to_owned(), "/home/dsh".to_owned())
            },
        ];

        let handshake_numbers = vec![
            commit_via_handshake(&mut handshake, 1, "c1"),
            {
                assert!(handshake.link_lost(1));
                commit_via_handshake(&mut handshake, 2, "c1")
            },
            {
                assert!(handshake.link_lost(2));
                commit_via_handshake(&mut handshake, 3, "c2")
            },
        ];

        assert_eq!(bridge_numbers, handshake_numbers);
        assert_eq!(bridge_numbers, [1, 2, 3]);
        assert_eq!(bridge.last_number(), handshake.last_number());
        assert!(bridge.is_ready());
        assert_eq!(
            handshake.current().map(|generation| generation.number),
            Some(bridge.last_number())
        );
    }
}
