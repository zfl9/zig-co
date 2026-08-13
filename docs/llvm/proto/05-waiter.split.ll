; ModuleID = '05-waiter.ll'
source_filename = "05-waiter.ll"

%child.ramp.Frame = type { ptr, ptr, ptr, ptr, i32, i32, i1 }
%parent.ramp.Frame = type { ptr, ptr, ptr, ptr, i1 }

@.fmt.produce = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.cdefers = private unnamed_addr constant [20 x i8] c"[child] defers run\0A\00"
@.fmt.woken = private unnamed_addr constant [26 x i8] c"[parent] woken result=%d\0A\00"
@.fmt.pdefers = private unnamed_addr constant [21 x i8] c"[parent] defers run\0A\00"
@child.ramp.resumers = private constant [3 x ptr] [ptr @child.ramp.resume, ptr @child.ramp.destroy, ptr @child.ramp.cleanup]
@parent.ramp.resumers = private constant [3 x ptr] [ptr @parent.ramp.resume, ptr @parent.ramp.destroy, ptr @parent.ramp.cleanup]

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare token @llvm.coro.id(i32, ptr readnone, ptr readonly captures(none), ptr) #0

; Function Attrs: nounwind
declare ptr @llvm.coro.begin(token, ptr writeonly) #1

; Function Attrs: nounwind
declare i8 @llvm.coro.suspend(token, i1) #1

; Function Attrs: nomerge nounwind
declare token @llvm.coro.save(ptr) #2

; Function Attrs: nounwind
declare void @llvm.coro.end(ptr, i1, token) #1

declare void @llvm.coro.resume(ptr)

declare void @llvm.coro.destroy(ptr)

; Function Attrs: nounwind memory(argmem: readwrite)
declare i1 @llvm.coro.done(ptr readonly captures(none)) #3

declare i32 @printf(ptr, ...)

define ptr @child.ramp(ptr %frame.storage, ptr %result.slot, ptr %waiter.slot, i32 %max) {
entry:
  %resume.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @child.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @child.ramp.destroy, ptr %destroy.addr, align 8
  %max.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 4
  store i32 %max, ptr %max.spill.addr, align 4
  %waiter.slot.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store ptr %waiter.slot, ptr %waiter.slot.spill.addr, align 8
  %result.slot.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store ptr %result.slot, ptr %result.slot.spill.addr, align 8
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 5
  store i32 0, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 4
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 0, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 0)
  %inc = add i32 0, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %complete

CoroSave:                                         ; preds = %entry
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 6
  store i1 false, ptr %index.addr5, align 1
  br label %AfterCoroEnd

complete:                                         ; preds = %entry
  %waiter.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  %waiter.slot.reload = load ptr, ptr %waiter.slot.reload.addr, align 8
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cdefers)
  %w = load ptr, ptr %waiter.slot.reload, align 8
  %has.waiter = icmp ne ptr %w, null
  br i1 %has.waiter, label %wake.waiter, label %CoroSave1

wake.waiter:                                      ; preds = %complete
  %0 = getelementptr inbounds { ptr, ptr }, ptr %w, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %w)
  br label %CoroSave1

CoroSave1:                                        ; preds = %complete, %wake.waiter
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %CoroSave, %CoroSave1
  ret ptr %frame.storage
}

define ptr @parent.ramp(ptr %frame.storage, ptr %child.hdl, ptr %result.slot, ptr %waiter.slot) {
entry:
  %resume.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @parent.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @parent.ramp.destroy, ptr %destroy.addr, align 8
  %waiter.slot.spill.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store ptr %waiter.slot, ptr %waiter.slot.spill.addr, align 8
  %result.slot.spill.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store ptr %result.slot, ptr %result.slot.spill.addr, align 8
  %0 = load ptr, ptr %child.hdl, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %read.result, label %CoroSave

CoroSave:                                         ; preds = %entry
  %index.addr5 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 4
  store i1 false, ptr %index.addr5, align 1
  %waiter.slot.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  %waiter.slot.reload = load ptr, ptr %waiter.slot.reload.addr, align 8
  store ptr %frame.storage, ptr %waiter.slot.reload, align 8
  br label %AfterCoroEnd

read.result:                                      ; preds = %entry
  %result.slot.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  %v = load i32, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.woken, i32 %v)
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.pdefers)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %read.result, %CoroSave
  ret ptr %frame.storage
}

define i32 @main() {
entry:
  %cbuf = alloca [256 x i8], align 32
  %pbuf = alloca [256 x i8], align 32
  %result = alloca i32, align 4
  %waiter = alloca ptr, align 8
  store ptr null, ptr %waiter, align 8
  %c.storage = getelementptr inbounds [256 x i8], ptr %cbuf, i32 0, i32 0
  %p.storage = getelementptr inbounds [256 x i8], ptr %pbuf, i32 0, i32 0
  %c.hdl = call ptr @child.ramp(ptr %c.storage, ptr %result, ptr %waiter, i32 3)
  %p.hdl = call ptr @parent.ramp(ptr %p.storage, ptr %c.hdl, ptr %result, ptr %waiter)
  br label %drive

drive:                                            ; preds = %fire, %poll, %entry
  %0 = load ptr, ptr %p.hdl, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %end, label %poll

poll:                                             ; preds = %drive
  %2 = load ptr, ptr %c.hdl, align 8
  %3 = icmp eq ptr %2, null
  br i1 %3, label %drive, label %fire

fire:                                             ; preds = %poll
  %4 = getelementptr inbounds { ptr, ptr }, ptr %c.hdl, i32 0, i32 0
  %5 = load ptr, ptr %4, align 8
  call fastcc void %5(ptr %c.hdl)
  br label %drive

end:                                              ; preds = %drive
  %6 = getelementptr inbounds { ptr, ptr }, ptr %p.hdl, i32 0, i32 1
  %7 = load ptr, ptr %6, align 8
  call fastcc void %7(ptr %p.hdl)
  ret i32 0
}

; Function Attrs: cold noreturn nounwind memory(inaccessiblemem: write)
declare void @llvm.trap() #4

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare ptr @llvm.coro.subfn.addr(ptr readonly captures(none), i8) #0

define internal fastcc void @child.ramp.resume(ptr noundef nonnull align 8 dereferenceable(48) %hdl) {
entry.resume:
  br label %resume.0.landing

CoroSave:                                         ; preds = %body.from.resume
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 6
  store i1 false, ptr %index.addr5, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.resume, %CoroSave
  %0 = phi i8 [ -1, %CoroSave ], [ 0, %entry.resume ]
  %cond1 = icmp eq i8 %0, 0
  br i1 %cond1, label %body.from.resume, label %CoroEnd

body.from.resume:                                 ; preds = %resume.0.landing
  %i.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc4 = add i32 %i.reload, 1
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  store i32 %inc4, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc4, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %inc4)
  %inc = add i32 %inc4, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %complete

complete:                                         ; preds = %body.from.resume
  %waiter.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 3
  %waiter.slot.reload = load ptr, ptr %waiter.slot.reload.addr, align 8
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cdefers)
  %w = load ptr, ptr %waiter.slot.reload, align 8
  %has.waiter = icmp ne ptr %w, null
  br i1 %has.waiter, label %wake.waiter, label %CoroSave1

wake.waiter:                                      ; preds = %complete
  %1 = getelementptr inbounds { ptr, ptr }, ptr %w, i32 0, i32 0
  %2 = load ptr, ptr %1, align 8
  call fastcc void %2(ptr %w)
  br label %CoroSave1

CoroSave1:                                        ; preds = %complete, %wake.waiter
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %resume.0.landing, %CoroSave1
  ret void
}

define internal fastcc void @child.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(48) %hdl) {
entry.destroy:
  %ResumeFn.addr1 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %CoroEnd, label %resume.0.landing

CoroSave:                                         ; preds = %body.from.resume
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 6
  store i1 false, ptr %index.addr5, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.destroy, %CoroSave
  %2 = phi i8 [ -1, %CoroSave ], [ 1, %entry.destroy ]
  %cond3 = icmp eq i8 %2, 0
  br i1 %cond3, label %body.from.resume, label %CoroEnd

body.from.resume:                                 ; preds = %resume.0.landing
  %i.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc4 = add i32 %i.reload, 1
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  store i32 %inc4, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc4, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %inc4)
  %inc = add i32 %inc4, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %complete

complete:                                         ; preds = %body.from.resume
  %waiter.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 3
  %waiter.slot.reload = load ptr, ptr %waiter.slot.reload.addr, align 8
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cdefers)
  %w = load ptr, ptr %waiter.slot.reload, align 8
  %has.waiter = icmp ne ptr %w, null
  br i1 %has.waiter, label %wake.waiter, label %CoroSave1

wake.waiter:                                      ; preds = %complete
  %3 = getelementptr inbounds { ptr, ptr }, ptr %w, i32 0, i32 0
  %4 = load ptr, ptr %3, align 8
  call fastcc void %4(ptr %w)
  br label %CoroSave1

CoroSave1:                                        ; preds = %complete, %wake.waiter
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %entry.destroy, %CoroSave1, %resume.0.landing
  ret void
}

define internal fastcc void @child.ramp.cleanup(ptr noundef nonnull align 8 dereferenceable(48) %hdl) {
entry.cleanup:
  %ResumeFn.addr1 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %CoroEnd, label %resume.0.landing

CoroSave:                                         ; preds = %body.from.resume
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 6
  store i1 false, ptr %index.addr5, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.cleanup, %CoroSave
  %2 = phi i8 [ -1, %CoroSave ], [ 1, %entry.cleanup ]
  %cond3 = icmp eq i8 %2, 0
  br i1 %cond3, label %body.from.resume, label %CoroEnd

body.from.resume:                                 ; preds = %resume.0.landing
  %i.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc4 = add i32 %i.reload, 1
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  store i32 %inc4, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc4, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %inc4)
  %inc = add i32 %inc4, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %complete

complete:                                         ; preds = %body.from.resume
  %waiter.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 3
  %waiter.slot.reload = load ptr, ptr %waiter.slot.reload.addr, align 8
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cdefers)
  %w = load ptr, ptr %waiter.slot.reload, align 8
  %has.waiter = icmp ne ptr %w, null
  br i1 %has.waiter, label %wake.waiter, label %CoroSave1

wake.waiter:                                      ; preds = %complete
  %3 = getelementptr inbounds { ptr, ptr }, ptr %w, i32 0, i32 0
  %4 = load ptr, ptr %3, align 8
  call fastcc void %4(ptr %w)
  br label %CoroSave1

CoroSave1:                                        ; preds = %complete, %wake.waiter
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %entry.cleanup, %CoroSave1, %resume.0.landing
  ret void
}

define internal fastcc void @parent.ramp.resume(ptr noundef nonnull align 8 dereferenceable(40) %hdl) {
entry.resume:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.resume
  br label %resume.0

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 0, label %suspend.block [
    i8 0, label %woken
    i8 1, label %cleanup
  ]

woken:                                            ; preds = %AfterCoroSuspend
  br label %read.result

read.result:                                      ; preds = %woken
  %result.slot.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  %v = load i32, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.woken, i32 %v)
  br label %final.suspend

final.suspend:                                    ; preds = %read.result
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.pdefers)
  br label %CoroSave1

CoroSave1:                                        ; preds = %final.suspend
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroSuspend3

CoroSuspend3:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %CoroSuspend3
  br label %AfterCoroSuspend4

AfterCoroSuspend4:                                ; preds = %resume.1.landing
  switch i8 -1, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:                                             ; preds = %AfterCoroSuspend4
  call void @llvm.trap()
  unreachable

cleanup:                                          ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend4, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @parent.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(40) %hdl) {
entry.destroy:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.destroy
  %ResumeFn.addr1 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %resume.1, label %Switch

Switch:                                           ; preds = %resume.entry
  br label %resume.0

resume.0:                                         ; preds = %Switch
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 1, label %suspend.block [
    i8 0, label %woken
    i8 1, label %cleanup
  ]

woken:                                            ; preds = %AfterCoroSuspend
  br label %read.result

read.result:                                      ; preds = %woken
  %result.slot.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  %v = load i32, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.woken, i32 %v)
  br label %final.suspend

final.suspend:                                    ; preds = %read.result
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.pdefers)
  br label %CoroSave1

CoroSave1:                                        ; preds = %final.suspend
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroSuspend3

CoroSuspend3:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend3
  %2 = phi i8 [ -1, %CoroSuspend3 ], [ 1, %resume.1 ]
  br label %AfterCoroSuspend4

AfterCoroSuspend4:                                ; preds = %resume.1.landing
  switch i8 %2, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:                                             ; preds = %AfterCoroSuspend4
  call void @llvm.trap()
  unreachable

cleanup:                                          ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend4, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @parent.ramp.cleanup(ptr noundef nonnull align 8 dereferenceable(40) %hdl) {
entry.cleanup:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.cleanup
  %ResumeFn.addr1 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %resume.1, label %Switch

Switch:                                           ; preds = %resume.entry
  br label %resume.0

resume.0:                                         ; preds = %Switch
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 1, label %suspend.block [
    i8 0, label %woken
    i8 1, label %cleanup
  ]

woken:                                            ; preds = %AfterCoroSuspend
  br label %read.result

read.result:                                      ; preds = %woken
  %result.slot.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  %v = load i32, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.woken, i32 %v)
  br label %final.suspend

final.suspend:                                    ; preds = %read.result
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.pdefers)
  br label %CoroSave1

CoroSave1:                                        ; preds = %final.suspend
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroSuspend3

CoroSuspend3:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend3
  %2 = phi i8 [ -1, %CoroSuspend3 ], [ 1, %resume.1 ]
  br label %AfterCoroSuspend4

AfterCoroSuspend4:                                ; preds = %resume.1.landing
  switch i8 %2, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:                                             ; preds = %AfterCoroSuspend4
  call void @llvm.trap()
  unreachable

cleanup:                                          ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend4, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

attributes #0 = { nocallback nofree nosync nounwind willreturn memory(argmem: read) }
attributes #1 = { nounwind }
attributes #2 = { nomerge nounwind }
attributes #3 = { nounwind memory(argmem: readwrite) }
attributes #4 = { cold noreturn nounwind memory(inaccessiblemem: write) }
