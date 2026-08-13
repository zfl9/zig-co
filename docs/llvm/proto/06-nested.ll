; ============================================================
; 06-nested.ll — 子帧作为父协程的 local var，自动嵌套进父帧
; 对应 Zig 语义:
;   const ChildFrame = struct { buffer: [256]u8, result: i32, awaiter: ?*anyframe };
;   suspend fn parent() void {
;       var cf: ChildFrame = .{...};          // ★ 子帧 = 父协程的局部变量
;       const h = child(&cf.buffer, &cf.result, 3);
;       while (!h.done()) { resume h; suspend; }
;       log("result = {}", cf.result);         // ★ 挂起之后继续使用 cf
;   }
; 验证点（本设计的承重墙）:
;   1. cf 是父协程的 local var；父协程挂起后 cf 的地址被继续使用
;      → LLVM def-use 分析必须把 cf 提升（spill）进父帧
;      → split 后 %parent.ramp.Frame 应包含 %ChildFrame 字段
;   2. 驱动只持有根帧（parent）一个 handle；整棵树只有一处内存
;      （这里在 main 的栈上，事件循环场景 = 每任务一次 malloc）
; ============================================================

declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare ptr @llvm.coro.begin(token, ptr)
declare i8 @llvm.coro.suspend(token, i1)
declare void @llvm.coro.end(ptr, i1, token)
declare void @llvm.coro.resume(ptr)
declare void @llvm.coro.destroy(ptr)
declare i1 @llvm.coro.done(ptr)
declare i32 @printf(ptr, ...)

; 前端定义的 child 帧结构体：LLVM buffer + 前端字段（result / awaiter）
%ChildFrame = type { [256 x i8], i32, ptr }

@.fmt.produce = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.result  = private unnamed_addr constant [20 x i8] c"[parent] result=%d\0A\00"

; ---------- child ----------
define ptr @child.ramp(ptr %frame.storage, ptr %result.slot, i32 %max) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  br label %body

body:
  %i = phi i32 [ 0, %entry ], [ %inc, %resume ]
  store i32 %i, ptr %result.slot
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %i)
  %inc = add i32 %i, 1
  %cond = icmp slt i32 %inc, %max
  br i1 %cond, label %suspend.normal, label %final.suspend

suspend.normal:
  %sus = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %sus, label %suspend.block [
    i8 0, label %resume
    i8 1, label %cleanup
  ]

resume:
  br label %body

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
define ptr @parent.ramp(ptr %frame.storage) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  ; ★ 子帧 = 父协程的局部变量（前端定义的 ChildFrame 结构体）
  %cf = alloca %ChildFrame, align 32
  %c.storage = getelementptr inbounds %ChildFrame, ptr %cf, i32 0, i32 0, i32 0
  %c.result  = getelementptr inbounds %ChildFrame, ptr %cf, i32 0, i32 1
  ; async 调用：child 用父协程 local 的 buffer 作为自己的帧
  %child.hdl = call ptr @child.ramp(ptr %c.storage, ptr %c.result, i32 3)
  br label %await.loop

await.loop:
  call void @llvm.coro.resume(ptr %child.hdl)
  %done = call i1 @llvm.coro.done(ptr %child.hdl)
  br i1 %done, label %read.result, label %self.suspend

self.suspend:
  %sus = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %sus, label %suspend.block [
    i8 0, label %await.loop
    i8 1, label %cleanup
  ]

read.result:
  ; ★ 父协程挂起之后继续使用 %cf 的字段 —— 这个 use 跨越挂起点，
  ;   迫使 LLVM 把 %cf 提升进父帧
  %v = load i32, ptr %c.result
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.result, i32 %v)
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

; ---------- 驱动：只持有根帧 ----------
define i32 @main() {
entry:
  %pbuf = alloca [256 x i8], align 32        ; 整个任务树只有这一处内存（栈上）
  %p.storage = getelementptr inbounds [256 x i8], ptr %pbuf, i32 0, i32 0
  %p.hdl = call ptr @parent.ramp(ptr %p.storage)
  br label %drive

drive:
  call void @llvm.coro.resume(ptr %p.hdl)
  %done = call i1 @llvm.coro.done(ptr %p.hdl)
  br i1 %done, label %end, label %drive

end:
  call void @llvm.coro.destroy(ptr %p.hdl)
  ret i32 0
}
