; ============================================================
; 05-waiter.ll — await 的 awaiter 链（push 模型，Zig 0.9 风格）
; 对应 Zig 语义:
;   suspend fn child(max: i32, out: *i32) void {
;       var i: i32 = 0;
;       while (i < max) : (i += 1) { out.* = i; suspend; }
;   }
;   suspend fn parent(child_hdl: Frame, out: *i32) void {
;       if (!child_hdl.done()) {          // 未完成 → 注册 waiter 并挂起
;           child_hdl.awaiter = @frame(); // （这里用 driver 提供的 waiter.slot 模拟）
;           suspend;
;       }
;       log("result = {}", out.*);        // 被 child 唤醒后读结果
;   }
; 驱动 = 事件循环: child 把 handle 注册到 epoll, 回调 fire 时 resume(child)
; 验证点:
;   1. waiter 注册 + 完成时级联唤醒（child 完成 → resume(waiter)）
;   2. 完成路径: 跑 defers → 唤醒 waiter → final suspend
;   3. 值类型帧模型下, child 完成后【无需 destroy】——defers 已由自己跑完,
;      内存归拥有者（这里是 driver 的栈）; destroy 只用于取消挂起中的帧
;   4. 父帧在"注册 waiter → 挂起"窗口用 coro.save 保证可恢复性
; ============================================================

declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare ptr @llvm.coro.begin(token, ptr)
declare i8 @llvm.coro.suspend(token, i1)
declare token @llvm.coro.save(ptr)
declare void @llvm.coro.end(ptr, i1, token)
declare void @llvm.coro.resume(ptr)
declare void @llvm.coro.destroy(ptr)
declare i1 @llvm.coro.done(ptr)
declare i32 @printf(ptr, ...)

@.fmt.produce = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.cdefers = private unnamed_addr constant [20 x i8] c"[child] defers run\0A\00"
@.fmt.woken   = private unnamed_addr constant [26 x i8] c"[parent] woken result=%d\0A\00"
@.fmt.pdefers = private unnamed_addr constant [21 x i8] c"[parent] defers run\0A\00"

; ---------- child ----------
define ptr @child.ramp(ptr %frame.storage, ptr %result.slot, ptr %waiter.slot, i32 %max) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  br label %body

body:
  %i = phi i32 [ 0, %entry ], [ %inc, %resume ]
  store i32 %i, ptr %result.slot            ; 产出值（result.slot 模拟帧内结果字段）
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %i)
  %inc = add i32 %i, 1
  %cond = icmp slt i32 %inc, %max
  br i1 %cond, label %suspend.normal, label %complete

suspend.normal:
  %sus = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %sus, label %suspend.block [
    i8 0, label %resume
    i8 1, label %cleanup
  ]

resume:
  br label %body

complete:
  ; ===== 完成路径顺序：跑 defers → 唤醒 waiter → final suspend =====
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cdefers)
  %w = load ptr, ptr %waiter.slot
  %has.waiter = icmp ne ptr %w, null
  br i1 %has.waiter, label %wake.waiter, label %final.suspend

wake.waiter:
  ; child 此刻仍在"运行中"（resume 函数未返回）——这是合法的：
  ; waiter 的契约是只读 result、不 resume/destroy child
  call void @llvm.coro.resume(ptr %w)
  br label %final.suspend

final.suspend:
  %s.f = call i8 @llvm.coro.suspend(token none, i1 true)
  switch i8 %s.f, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:
  call void @llvm.trap()
  unreachable

cleanup:
  br label %suspend.block

suspend.block:
  call void @llvm.coro.end(ptr %hdl, i1 false, token none)
  ret ptr %hdl
}

; ---------- parent ----------
define ptr @parent.ramp(ptr %frame.storage, ptr %child.hdl, ptr %result.slot, ptr %waiter.slot) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  ; await 快路径：child 已完成 → 直接读结果，不挂起
  %c.done = call i1 @llvm.coro.done(ptr %child.hdl)
  br i1 %c.done, label %read.result, label %register.waiter

register.waiter:
  ; coro.save：先让父帧"可被恢复"，再注册 waiter（防止注册窗口内被提前唤醒）
  %save = call token @llvm.coro.save(ptr %hdl)
  store ptr %hdl, ptr %waiter.slot          ; 把自己注册为 child 的 waiter
  %sus = call i8 @llvm.coro.suspend(token %save, i1 false)
  switch i8 %sus, label %suspend.block [
    i8 0, label %woken
    i8 1, label %cleanup
  ]

woken:
  br label %read.result

read.result:
  %v = load i32, ptr %result.slot           ; 被唤醒后读 child 的结果
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.woken, i32 %v)
  br label %final.suspend

final.suspend:
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.pdefers)
  %s.f = call i8 @llvm.coro.suspend(token none, i1 true)
  switch i8 %s.f, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:
  call void @llvm.trap()
  unreachable

cleanup:
  ; 注意：值类型帧模型下，child 完成后【不需要】destroy ——
  ; child 的 defers 已自己跑完，其帧内存由拥有者（driver 栈）回收。
  ; destroy 只用于"取消挂起中的帧"的场景（跑它的 defers）。
  br label %suspend.block

suspend.block:
  call void @llvm.coro.end(ptr %hdl, i1 false, token none)
  ret ptr %hdl
}

; ---------- 驱动 = 事件循环 ----------
define i32 @main() {
entry:
  %cbuf = alloca [256 x i8], align 32          ; child 帧内存（栈上）
  %pbuf = alloca [256 x i8], align 32          ; parent 帧内存（栈上）
  %result = alloca i32, align 4                ; 模拟 child 帧内 result 字段
  %waiter = alloca ptr, align 8                ; 模拟 child 帧内 awaiter 字段
  store ptr null, ptr %waiter
  %c.storage = getelementptr inbounds [256 x i8], ptr %cbuf, i32 0, i32 0
  %p.storage = getelementptr inbounds [256 x i8], ptr %pbuf, i32 0, i32 0

  %c.hdl = call ptr @child.ramp(ptr %c.storage, ptr %result, ptr %waiter, i32 3)
  %p.hdl = call ptr @parent.ramp(ptr %p.storage, ptr %c.hdl, ptr %result, ptr %waiter)

  br label %drive

drive:
  %p.done = call i1 @llvm.coro.done(ptr %p.hdl)
  br i1 %p.done, label %end, label %poll

poll:
  ; 模拟 epoll：child 已把 handle 注册为事件源，就绪才 fire
  %c.done = call i1 @llvm.coro.done(ptr %c.hdl)
  br i1 %c.done, label %drive, label %fire

fire:
  call void @llvm.coro.resume(ptr %c.hdl)      ; 事件回调：唤醒 child
  br label %drive

end:
  call void @llvm.coro.destroy(ptr %p.hdl)     ; 收尾：跑 parent 清理协议
  ret i32 0
}
