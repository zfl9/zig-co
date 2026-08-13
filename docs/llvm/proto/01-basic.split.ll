; ModuleID = '01-basic.ll'
source_filename = "01-basic.ll"

%counter.ramp.Frame = type { ptr, ptr, i32, i32, i1 }

@.fmt.suspend = private unnamed_addr constant [21 x i8] c"[coro] suspend i=%d\0A\00"
@.fmt.destroy = private unnamed_addr constant [21 x i8] c"[coro] destroy i=%d\0A\00"
@.fmt.free = private unnamed_addr constant [24 x i8] c"[coro] coro.free -> %p\0A\00"
@.fmt.hdl = private unnamed_addr constant [29 x i8] c"[main] storage=%p handle=%p\0A\00"
@counter.ramp.resumers = private constant [3 x ptr] [ptr @counter.ramp.resume, ptr @counter.ramp.destroy, ptr @counter.ramp.cleanup]

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare token @llvm.coro.id(i32, ptr readnone, ptr readonly captures(none), ptr) #0

; Function Attrs: nounwind
declare ptr @llvm.coro.begin(token, ptr writeonly) #1

; Function Attrs: nounwind
declare i8 @llvm.coro.suspend(token, i1) #1

; Function Attrs: nounwind memory(argmem: read)
declare ptr @llvm.coro.free(token, ptr readonly captures(none)) #2

; Function Attrs: nounwind
declare void @llvm.coro.end(ptr, i1, token) #1

declare void @llvm.coro.resume(ptr)

declare void @llvm.coro.destroy(ptr)

declare i32 @printf(ptr, ...)

define ptr @counter.ramp(ptr %frame.storage, i32 %start, i32 %limit) {
entry:
  %resume.addr = getelementptr inbounds nuw %counter.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @counter.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %counter.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @counter.ramp.destroy, ptr %destroy.addr, align 8
  %limit.spill.addr = getelementptr inbounds %counter.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store i32 %limit, ptr %limit.spill.addr, align 4
  %i.spill.addr = getelementptr inbounds %counter.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store i32 %start, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.suspend, i32 %start)
  %inc = add i32 %start, 1
  %index.addr7 = getelementptr inbounds nuw %counter.ramp.Frame, ptr %frame.storage, i32 0, i32 4
  store i1 false, ptr %index.addr7, align 1
  ret ptr %frame.storage
}

define i32 @main() {
entry:
  %buf = alloca [256 x i8], align 32
  %storage = getelementptr inbounds [256 x i8], ptr %buf, i32 0, i32 0
  %hdl = call ptr @counter.ramp(ptr %storage, i32 10, i32 13)
  %p = call i32 (ptr, ...) @printf(ptr @.fmt.hdl, ptr %storage, ptr %hdl)
  %0 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %hdl)
  %2 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %3 = load ptr, ptr %2, align 8
  call fastcc void %3(ptr %hdl)
  %4 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %5 = load ptr, ptr %4, align 8
  call fastcc void %5(ptr %hdl)
  %6 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 1
  %7 = load ptr, ptr %6, align 8
  call fastcc void %7(ptr %hdl)
  ret i32 0
}

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare ptr @llvm.coro.subfn.addr(ptr readonly captures(none), i8) #0

; Function Attrs: nomerge nounwind
declare token @llvm.coro.save(ptr) #3

define internal fastcc void @counter.ramp.resume(ptr noundef nonnull align 8 dereferenceable(32) %hdl) {
entry.resume:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.resume
  br label %resume.0

loop:                                             ; preds = %loop.from.resume.part
  %i.spill.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i32 %inc1, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.suspend, i32 %inc1)
  %inc = add i32 %inc1, 1
  br label %CoroSave

CoroSave:                                         ; preds = %loop
  %index.addr7 = getelementptr inbounds nuw %counter.ramp.Frame, ptr %hdl, i32 0, i32 4
  store i1 false, ptr %index.addr7, align 1
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %CoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %0 = phi i8 [ -1, %CoroSuspend ], [ 0, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %0, label %suspend.block [
    i8 0, label %resume.part
    i8 1, label %destroy.part
  ]

resume.part:                                      ; preds = %AfterCoroSuspend
  %i.reload.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %limit.reload.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 2
  %limit.reload = load i32, ptr %limit.reload.addr, align 4
  %inc2 = add i32 %i.reload, 1
  %cond = icmp slt i32 %inc2, %limit.reload
  br i1 %cond, label %loop.from.resume.part, label %cleanup

loop.from.resume.part:                            ; preds = %resume.part
  %i.reload.addr3 = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload4 = load i32, ptr %i.reload.addr3, align 4
  %inc1 = add i32 %i.reload4, 1
  br label %loop

destroy.part:                                     ; preds = %AfterCoroSuspend
  %i.reload.addr5 = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload6 = load i32, ptr %i.reload.addr5, align 4
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.destroy, i32 %i.reload6)
  br label %cleanup

cleanup:                                          ; preds = %destroy.part, %resume.part
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.free, ptr %hdl)
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @counter.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(32) %hdl) {
entry.destroy:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.destroy
  br label %resume.0

loop:                                             ; preds = %loop.from.resume.part
  %i.spill.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i32 %inc1, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.suspend, i32 %inc1)
  %inc = add i32 %inc1, 1
  br label %CoroSave

CoroSave:                                         ; preds = %loop
  %index.addr7 = getelementptr inbounds nuw %counter.ramp.Frame, ptr %hdl, i32 0, i32 4
  store i1 false, ptr %index.addr7, align 1
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %CoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %0 = phi i8 [ -1, %CoroSuspend ], [ 1, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %0, label %suspend.block [
    i8 0, label %resume.part
    i8 1, label %destroy.part
  ]

resume.part:                                      ; preds = %AfterCoroSuspend
  %i.reload.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %limit.reload.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 2
  %limit.reload = load i32, ptr %limit.reload.addr, align 4
  %inc2 = add i32 %i.reload, 1
  %cond = icmp slt i32 %inc2, %limit.reload
  br i1 %cond, label %loop.from.resume.part, label %cleanup

loop.from.resume.part:                            ; preds = %resume.part
  %i.reload.addr3 = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload4 = load i32, ptr %i.reload.addr3, align 4
  %inc1 = add i32 %i.reload4, 1
  br label %loop

destroy.part:                                     ; preds = %AfterCoroSuspend
  %i.reload.addr5 = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload6 = load i32, ptr %i.reload.addr5, align 4
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.destroy, i32 %i.reload6)
  br label %cleanup

cleanup:                                          ; preds = %destroy.part, %resume.part
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.free, ptr %hdl)
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @counter.ramp.cleanup(ptr noundef nonnull align 8 dereferenceable(32) %hdl) {
entry.cleanup:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.cleanup
  br label %resume.0

loop:                                             ; preds = %loop.from.resume.part
  %i.spill.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i32 %inc1, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.suspend, i32 %inc1)
  %inc = add i32 %inc1, 1
  br label %CoroSave

CoroSave:                                         ; preds = %loop
  %index.addr7 = getelementptr inbounds nuw %counter.ramp.Frame, ptr %hdl, i32 0, i32 4
  store i1 false, ptr %index.addr7, align 1
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %CoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %0 = phi i8 [ -1, %CoroSuspend ], [ 1, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %0, label %suspend.block [
    i8 0, label %resume.part
    i8 1, label %destroy.part
  ]

resume.part:                                      ; preds = %AfterCoroSuspend
  %i.reload.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %limit.reload.addr = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 2
  %limit.reload = load i32, ptr %limit.reload.addr, align 4
  %inc2 = add i32 %i.reload, 1
  %cond = icmp slt i32 %inc2, %limit.reload
  br i1 %cond, label %loop.from.resume.part, label %cleanup

loop.from.resume.part:                            ; preds = %resume.part
  %i.reload.addr3 = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload4 = load i32, ptr %i.reload.addr3, align 4
  %inc1 = add i32 %i.reload4, 1
  br label %loop

destroy.part:                                     ; preds = %AfterCoroSuspend
  %i.reload.addr5 = getelementptr inbounds %counter.ramp.Frame, ptr %hdl, i32 0, i32 3
  %i.reload6 = load i32, ptr %i.reload.addr5, align 4
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.destroy, i32 %i.reload6)
  br label %cleanup

cleanup:                                          ; preds = %destroy.part, %resume.part
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.free, ptr null)
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

attributes #0 = { nocallback nofree nosync nounwind willreturn memory(argmem: read) }
attributes #1 = { nounwind }
attributes #2 = { nounwind memory(argmem: read) }
attributes #3 = { nomerge nounwind }
