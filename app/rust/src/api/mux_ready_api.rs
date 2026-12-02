//! Mux ready 代次账本的 FFI 入口。
//!
//! FRB 2.13 只从 `crate::api` 下收集类型与 impl：`crate::mux_ready_bridge` 里
//! 的真实账本 `MuxReadyLedger` 不出现在任何 api 函数签名里，会被剪掉，且别的
//! 模块里的 impl 不被收集。因此这里放一个包装类型，5 个 sync 方法全部委托给
//! 它（语义与测试都在 `crate::mux_ready_bridge`），Dart 侧只看到一个
//! `MuxReadyBridge` 类。

/// 一个 mux 的 ready 代次账本；对 Dart 是 opaque 类。
///
/// 每个实例属于一个 mux：实例之间不共享历史，新实例从 0 开始。
#[flutter_rust_bridge::frb(opaque)]
pub struct MuxReadyBridge {
    inner: crate::mux_ready_bridge::MuxReadyLedger,
}

impl MuxReadyBridge {
    /// 新账本：无当前代次，`lastNumber` 为 0。
    #[flutter_rust_bridge::frb(sync)]
    pub fn new() -> Self {
        Self {
            inner: crate::mux_ready_bridge::MuxReadyLedger::new(),
        }
    }

    /// 提交一次已接受的 ready，返回新的代次号（从 1 开始，单调递增）。
    #[flutter_rust_bridge::frb(sync)]
    pub fn commit(&mut self, client_id: String, home: String) -> u64 {
        self.inner.commit(client_id, home)
    }

    /// 断线/关闭：清当前代次，保留 `lastNumber`。
    #[flutter_rust_bridge::frb(sync)]
    pub fn clear(&mut self) {
        self.inner.clear();
    }

    /// 已接受的 ready 个数：0 表示从未提交；`clear` 不回退。
    #[flutter_rust_bridge::frb(sync)]
    pub fn last_number(&self) -> u64 {
        self.inner.last_number()
    }

    /// 当前是否有已提交且尚未清空的代次（只读诊断）。
    #[flutter_rust_bridge::frb(sync)]
    pub fn is_ready(&self) -> bool {
        self.inner.is_ready()
    }
}
