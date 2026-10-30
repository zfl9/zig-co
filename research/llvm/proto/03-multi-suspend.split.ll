; ModuleID = '03-multi-suspend.ll'
source_filename = "03-multi-suspend.ll"

%pingpong.ramp.Frame = type { ptr, ptr, i32, i1 }

@.fmt.a = private unnamed_addr constant [15 x i8] c"[coro] A i=%d\0A\00"
@.fmt.b = private unnamed_addr constant [15 x i8] c"[coro] B i=%d\0A\00"
@.fmt.cb = private unnamed_addr constant [28 x i8] c"[coro] callback registered\0A\00"
@pingpong.ramp.resumers = private constant [3 x ptr] [ptr @pingpong.ramp.resume, ptr @pingpong.ramp.destroy, ptr @pingpong.ramp.cleanup]

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare token @llvm.coro.id(i32, ptr readnone, ptr readonly captures(none), ptr) #0

; Function Attrs: nounwind
declare ptr @llvm.coro.begin(token, ptr writeonly) #1

; Function Attrs: nounwind
declare i8 @llvm.coro.suspend(token, i1) #1

; Function Attrs: nomerge nounwind
declare token @llvm.coro.save(ptr) #2

; Function Attrs: nounwind memory(argmem: read)
declare ptr @llvm.coro.free(token, ptr readonly captures(none)) #3

; Function Attrs: nounwind
declare void @llvm.coro.end(ptr, i1, token) #1

declare void @llvm.coro.resume(ptr)

declare void @llvm.coro.destroy(ptr)

declare i32 @printf(ptr, ...)

define ptr @pingpong.ramp(ptr %frame.storage, i32 %n) {
entry:
  %resume.addr = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @pingpong.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @pingpong.ramp.destroy, ptr %destroy.addr, align 8
  %i.spill.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store i32 %n, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.a, i32 %n)
  %i1 = add i32 %n, 1
  %index.addr11 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store i1 false, ptr %index.addr11, align 1
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cb)
  ret ptr %frame.storage
}

define i32 @main() {
entry:
  %buf = alloca [256 x i8], align 32
  %storage = getelementptr inbounds [256 x i8], ptr %buf, i32 0, i32 0
  %hdl = call ptr @pingpong.ramp(ptr %storage, i32 100)
  %0 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %hdl)
  %2 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %3 = load ptr, ptr %2, align 8
  call fastcc void %3(ptr %hdl)
  %4 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %5 = load ptr, ptr %4, align 8
  call fastcc void %5(ptr %hdl)
  %6 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 0
  %7 = load ptr, ptr %6, align 8
  call fastcc void %7(ptr %hdl)
  %8 = getelementptr inbounds { ptr, ptr }, ptr %hdl, i32 0, i32 1
  %9 = load ptr, ptr %8, align 8
  call fastcc void %9(ptr %hdl)
  ret i32 0
}

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare ptr @llvm.coro.subfn.addr(ptr readonly captures(none), i8) #0

define internal fastcc void @pingpong.ramp.resume(ptr noundef nonnull align 8 dereferenceable(24) %hdl) {
entry.resume:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.resume
  %index.addr = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  %index = load i1, ptr %index.addr, align 1
  switch i1 %index, label %unreachable [
    i1 false, label %resume.0
    i1 true, label %resume.1
  ]

phase.a:                                          ; preds = %phase.a.from.AfterCoroSuspend4
  %i.spill.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  store i32 %i27, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.a, i32 %i27)
  %i1 = add i32 %i27, 1
  br label %CoroSave

CoroSave:                                         ; preds = %phase.a
  %index.addr11 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr11, align 1
  br label %AfterCoroSave

AfterCoroSave:                                    ; preds = %CoroSave
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cb)
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %AfterCoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %0 = phi i8 [ -1, %CoroSuspend ], [ 0, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %0, label %suspend.block [
    i8 0, label %phase.b
    i8 1, label %cleanup
  ]

phase.b:                                          ; preds = %AfterCoroSuspend
  %i.reload.addr9 = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  %i.reload10 = load i32, ptr %i.reload.addr9, align 4
  %i16 = add i32 %i.reload10, 1
  %i15 = add i32 %i.reload10, 1
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.b, i32 %i16)
  %i2 = add i32 %i15, 1
  br label %CoroSave1

CoroSave1:                                        ; preds = %phase.b
  %index.addr12 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 true, ptr %index.addr12, align 1
  br label %CoroSuspend3

CoroSuspend3:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend3
  %1 = phi i8 [ -1, %CoroSuspend3 ], [ 0, %resume.1 ]
  br label %AfterCoroSuspend4

AfterCoroSuspend4:                                ; preds = %resume.1.landing
  switch i8 %1, label %suspend.block [
    i8 0, label %phase.a.from.AfterCoroSuspend4
    i8 1, label %cleanup
  ]

phase.a.from.AfterCoroSuspend4:                   ; preds = %AfterCoroSuspend4
  %i.reload.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %i18 = add i32 %i.reload, 1
  %i27 = add i32 %i18, 1
  br label %phase.a

cleanup:                                          ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend4, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void

unreachable:                                      ; preds = %resume.entry
  unreachable
}

define internal fastcc void @pingpong.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(24) %hdl) {
entry.destroy:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.destroy
  %index.addr = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  %index = load i1, ptr %index.addr, align 1
  switch i1 %index, label %unreachable [
    i1 false, label %resume.0
    i1 true, label %resume.1
  ]

phase.a:                                          ; preds = %phase.a.from.AfterCoroSuspend4
  %i.spill.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  store i32 %i27, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.a, i32 %i27)
  %i1 = add i32 %i27, 1
  br label %CoroSave

CoroSave:                                         ; preds = %phase.a
  %index.addr11 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr11, align 1
  br label %AfterCoroSave

AfterCoroSave:                                    ; preds = %CoroSave
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cb)
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %AfterCoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %0 = phi i8 [ -1, %CoroSuspend ], [ 1, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %0, label %suspend.block [
    i8 0, label %phase.b
    i8 1, label %cleanup
  ]

phase.b:                                          ; preds = %AfterCoroSuspend
  %i.reload.addr9 = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  %i.reload10 = load i32, ptr %i.reload.addr9, align 4
  %i16 = add i32 %i.reload10, 1
  %i15 = add i32 %i.reload10, 1
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.b, i32 %i16)
  %i2 = add i32 %i15, 1
  br label %CoroSave1

CoroSave1:                                        ; preds = %phase.b
  %index.addr12 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 true, ptr %index.addr12, align 1
  br label %CoroSuspend3

CoroSuspend3:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend3
  %1 = phi i8 [ -1, %CoroSuspend3 ], [ 1, %resume.1 ]
  br label %AfterCoroSuspend4

AfterCoroSuspend4:                                ; preds = %resume.1.landing
  switch i8 %1, label %suspend.block [
    i8 0, label %phase.a.from.AfterCoroSuspend4
    i8 1, label %cleanup
  ]

phase.a.from.AfterCoroSuspend4:                   ; preds = %AfterCoroSuspend4
  %i.reload.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %i18 = add i32 %i.reload, 1
  %i27 = add i32 %i18, 1
  br label %phase.a

cleanup:                                          ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend4, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void

unreachable:                                      ; preds = %resume.entry
  unreachable
}

define internal fastcc void @pingpong.ramp.cleanup(ptr noundef nonnull align 8 dereferenceable(24) %hdl) {
entry.cleanup:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.cleanup
  %index.addr = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  %index = load i1, ptr %index.addr, align 1
  switch i1 %index, label %unreachable [
    i1 false, label %resume.0
    i1 true, label %resume.1
  ]

phase.a:                                          ; preds = %phase.a.from.AfterCoroSuspend4
  %i.spill.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  store i32 %i27, ptr %i.spill.addr, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.a, i32 %i27)
  %i1 = add i32 %i27, 1
  br label %CoroSave

CoroSave:                                         ; preds = %phase.a
  %index.addr11 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr11, align 1
  br label %AfterCoroSave

AfterCoroSave:                                    ; preds = %CoroSave
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.cb)
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %AfterCoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %resume.entry
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %0 = phi i8 [ -1, %CoroSuspend ], [ 1, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %0, label %suspend.block [
    i8 0, label %phase.b
    i8 1, label %cleanup
  ]

phase.b:                                          ; preds = %AfterCoroSuspend
  %i.reload.addr9 = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  %i.reload10 = load i32, ptr %i.reload.addr9, align 4
  %i16 = add i32 %i.reload10, 1
  %i15 = add i32 %i.reload10, 1
  %p3 = call i32 (ptr, ...) @printf(ptr @.fmt.b, i32 %i16)
  %i2 = add i32 %i15, 1
  br label %CoroSave1

CoroSave1:                                        ; preds = %phase.b
  %index.addr12 = getelementptr inbounds nuw %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 true, ptr %index.addr12, align 1
  br label %CoroSuspend3

CoroSuspend3:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend3
  %1 = phi i8 [ -1, %CoroSuspend3 ], [ 1, %resume.1 ]
  br label %AfterCoroSuspend4

AfterCoroSuspend4:                                ; preds = %resume.1.landing
  switch i8 %1, label %suspend.block [
    i8 0, label %phase.a.from.AfterCoroSuspend4
    i8 1, label %cleanup
  ]

phase.a.from.AfterCoroSuspend4:                   ; preds = %AfterCoroSuspend4
  %i.reload.addr = getelementptr inbounds %pingpong.ramp.Frame, ptr %hdl, i32 0, i32 2
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %i18 = add i32 %i.reload, 1
  %i27 = add i32 %i18, 1
  br label %phase.a

cleanup:                                          ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend4, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void

unreachable:                                      ; preds = %resume.entry
  unreachable
}

attributes #0 = { nocallback nofree nosync nounwind willreturn memory(argmem: read) }
attributes #1 = { nounwind }
attributes #2 = { nomerge nounwind }
attributes #3 = { nounwind memory(argmem: read) }
