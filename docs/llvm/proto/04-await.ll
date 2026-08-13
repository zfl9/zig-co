; ============================================================
; 04-await.ll — await 父子帧原型
; 对应 Zig 语义:
;   suspend fn child(max: i32, out: *i32) void {
;       var i: i32 = 0;
;       while (i < max) : (i += 1) { out.* = i; suspend; }
;   }
;   suspend fn parent(max: i32, out: *i32) void {
;       const h = child(max, out);          // async 调用: 跑到第一个挂起点
;       while (!h.done()) { resume h; suspend; }  // await
;   }
; 驱动: main 循环 resume parent 直到 done, 然后 destroy parent
;       (parent 的 cleanup 负责 destroy child —— "销毁父帧 = 销毁子树")
; 验证点:
;   1. final suspend → coro.done 可查询（await 完成判断）
;   2. 子帧句柄跨父挂起点存活 → 自动 spill 进父帧
;   3. 销毁父帧级联销毁子帧（Zig 的帧生命周期语义基础）
; ============================================================

declare token @llvm.coro.id(i32, ptr, ptr, ptr)
declare ptr @llvm.coro.begin(token, ptr)
declare i8 @llvm.coro.suspend(token, i1)
declare ptr @llvm.coro.free(token, ptr)
declare void @llvm.coro.end(ptr, i1, token)
declare void @llvm.coro.resume(ptr)
declare void @llvm.coro.destroy(ptr)
declare i1 @llvm.coro.done(ptr)
declare i32 @printf(ptr, ...)

@.fmt.child         = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.parent.done   = private unnamed_addr constant [21 x i8] c"[parent] child done\0A\00"
@.fmt.parent.destry = private unnamed_addr constant [30 x i8] c"[parent] destroy (child too)\0A\00"

; ---------- child ----------
define ptr @child.ramp(ptr %frame.storage, ptr %result.slot, i32 %max) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  br label %body

body:
  %i = phi i32 [ 0, %entry ], [ %inc, %resume ]
  store i32 %i, ptr %result.slot          ; 模拟"产出"一个值
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.child, i32 %i)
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
  ; final suspend：完成后停在这里，coro.done() 可查询
  %s.f = call i8 @llvm.coro.suspend(token none, i1 true)
  switch i8 %s.f, label %suspend.block [
    i8 0, label %trap          ; resume 一个已完成的帧 = UB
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
define ptr @parent.ramp(ptr %frame.storage, ptr %child.storage, ptr %result.slot, i32 %max) presplitcoroutine {
entry:
  %id = call token @llvm.coro.id(i32 16, ptr null, ptr null, ptr null)
  %hdl = call ptr @llvm.coro.begin(token %id, ptr %frame.storage)
  ; async 调用: 子协程同步跑到它的第一个挂起点
  %child.hdl = call ptr @child.ramp(ptr %child.storage, ptr %result.slot, i32 %max)
  br label %await.loop

await.loop:
  call void @llvm.coro.resume(ptr %child.hdl)   ; child.hdl 跨挂起存活 → spill 进父帧
  %done = call i1 @llvm.coro.done(ptr %child.hdl)
  br i1 %done, label %final.suspend, label %parent.suspend

parent.suspend:
  %sus = call i8 @llvm.coro.suspend(token none, i1 false)
  switch i8 %sus, label %suspend.block [
    i8 0, label %await.loop
    i8 1, label %cleanup
  ]

final.suspend:
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.parent.done)
  %s.f = call i8 @llvm.coro.suspend(token none, i1 true)
  switch i8 %s.f, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:
  call void @llvm.trap()
  unreachable

cleanup:
  ; ===== Zig 帧生命周期语义: 销毁父帧 → 级联销毁子帧 =====
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.parent.destry)
  call void @llvm.coro.destroy(ptr %child.hdl)
  br label %suspend.block

suspend.block:
  call void @llvm.coro.end(ptr %hdl, i1 false, token none)
  ret ptr %hdl
}

; ---------- 驱动 ----------
define i32 @main() {
entry:
  %pbuf = alloca [256 x i8], align 32
  %cbuf = alloca [256 x i8], align 32
  %result = alloca i32, align 4
  %p.storage = getelementptr inbounds [256 x i8], ptr %pbuf, i32 0, i32 0
  %c.storage = getelementptr inbounds [256 x i8], ptr %cbuf, i32 0, i32 0
  %p.hdl = call ptr @parent.ramp(ptr %p.storage, ptr %c.storage, ptr %result, i32 4)
  br label %drive

drive:
  call void @llvm.coro.resume(ptr %p.hdl)
  %done = call i1 @llvm.coro.done(ptr %p.hdl)
  br i1 %done, label %end, label %drive

end:
  call void @llvm.coro.destroy(ptr %p.hdl)   ; 级联销毁 child
  ret i32 0
}
