//! z 协程运行时任务头类型（z-pass 新架构）。
//!
//! `@Task()` 由 Sema 按 root 的 `ztask_meta` 实例化本文件 `Task` 泛型合成，
//! 语义见 `docs/sessions/2026-09-04-z-semantics-spec.md` §2。
//! 唯一形态：只有 `*@Task()`（擦除），无值类型、无变体。
//! root frame 内存尾随 `@Task()` 之后（`@spawn` 分配总量 = `@sizeOf(@Task()) + frame_size`）。

/// 编译器合成 `@Task()` 的模板。参数全由 Sema 按 `ztask_meta`（缺省 void/struct{}）具现：
/// * `Meta`：用户 TCB 类型（`ztask_meta` 本体；无声明时为空 struct）
/// * `ResultType`：`ztask_meta.ResultType`（root 结果类型；spawn 目标返回检查）
/// * `ResumeArg`：`ztask_meta.ResumeArg`（`@yield` 返回 / `@resume` 参数）
/// z-pass L2a：spawn 分配 helper（Sema 发射调用，size 传占位 0，pass 回填总量）。
/// 返回 error union（Sema 发原生 try 拥有错误路径，pass 只消费成功值。
/// A方案：pass 不可手造跨类型错误返回（isNextRet/ret_ptr 陷阱，见 spawn0 案），
/// 错误 lowering 恒属 Sema）。
pub fn spawn_alloc(a: @import("mem.zig").Allocator, n: usize) error{OutOfMemory}![]u8 {
    return a.alloc(u8, n);
}
/// z_fn 的 FuncType 返回类型即此（Sema 导航引用，见 `Sema.getZActorRetTy`）。
pub const ActorRet = enum {
    /// 挂起（存 pc 后级联上浮；调用方读到即存自己的 pc 并上浮）。
    yielded,
    /// 完成（result 已写入 caller 槽或 `state.done`；调用方读 canceling 决定继续/上浮）。
    done,
};

pub fn Task(
    comptime Meta: type,
    comptime ResultType: type,
    comptime ResumeArg: type,
) type {
    return struct {
        meta: Meta,
        /// 隐藏位：取消请求标志（协作式；leaf 经 `@task().canceling` 或 resume_arg 感知）。
        canceling: bool,
        state: union(enum) {
            /// 执行中（瞬态，驱动侧不可见）。
            running,
            /// 挂起（驱动侧可见，可 `@resume`）。
            yielded,
            /// resume 注入 arg（瞬态；`@yield` 醒来消费后切回 `.running`）。
            resuming: ResumeArg,
            /// 终态，payload = root 结果（callee 经 result 指针直写）。
            done: ResultType,
            /// 终态（与 `.done` 互斥，协作式取消终局）。
            canceled,
        },
    };
}
