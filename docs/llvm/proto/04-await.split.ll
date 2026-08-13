; ModuleID = '04-await.ll'
source_filename = "04-await.ll"

%child.ramp.Frame = type { ptr, ptr, ptr, i32, i32, i1 }
%parent.ramp.Frame = type { ptr, ptr, ptr, i1 }

@.fmt.child = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.parent.done = private unnamed_addr constant [21 x i8] c"[parent] child done\0A\00"
@.fmt.parent.destry = private unnamed_addr constant [30 x i8] c"[parent] destroy (child too)\0A\00"
@child.ramp.resumers = private constant [3 x ptr] [ptr @child.ramp.resume, ptr @child.ramp.destroy, ptr @child.ramp.cleanup]
@parent.ramp.resumers = private constant [3 x ptr] [ptr @parent.ramp.resume, ptr @parent.ramp.destroy, ptr @parent.ramp.cleanup]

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

; Function Attrs: nounwind memory(argmem: readwrite)
declare i1 @llvm.coro.done(ptr readonly captures(none)) #3

declare i32 @printf(ptr, ...)

define ptr @child.ramp(ptr %frame.storage, ptr %result.slot, i32 %max) {
entry:
  %resume.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @child.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @child.ramp.destroy, ptr %destroy.addr, align 8
  %max.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store i32 %max, ptr %max.spill.addr, align 4
  %result.slot.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store ptr %result.slot, ptr %result.slot.spill.addr, align 8
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 4
  store i32 0, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 0, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.child, i32 0)
  %inc = add i32 0, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %CoroSave1

CoroSave:                                         ; preds = %entry
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 5
  store i1 false, ptr %index.addr5, align 1
  br label %AfterCoroEnd

CoroSave1:                                        ; preds = %entry
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %CoroSave, %CoroSave1
  ret ptr %frame.storage
}

define ptr @parent.ramp(ptr %frame.storage, ptr %child.storage, ptr %result.slot, i32 %max) {
entry:
  %resume.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @parent.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @parent.ramp.destroy, ptr %destroy.addr, align 8
  %child.hdl = call ptr @child.ramp(ptr %child.storage, ptr %result.slot, i32 %max)
  %child.hdl.spill.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store ptr %child.hdl, ptr %child.hdl.spill.addr, align 8
  %child.hdl.reload.addr8 = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  %child.hdl.reload9 = load ptr, ptr %child.hdl.reload.addr8, align 8
  %child.hdl.reload.addr4 = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  %child.hdl.reload5 = load ptr, ptr %child.hdl.reload.addr4, align 8
  %0 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload5, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %child.hdl.reload9)
  %2 = load ptr, ptr %child.hdl.reload5, align 8
  %3 = icmp eq ptr %2, null
  br i1 %3, label %final.suspend, label %CoroSave

CoroSave:                                         ; preds = %entry
  %index.addr10 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store i1 false, ptr %index.addr10, align 1
  br label %AfterCoroEnd

final.suspend:                                    ; preds = %entry
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.parent.done)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %final.suspend, %CoroSave
  ret ptr %frame.storage
}

define i32 @main() {
entry:
  %pbuf = alloca [256 x i8], align 32
  %cbuf = alloca [256 x i8], align 32
  %result = alloca i32, align 4
  %p.storage = getelementptr inbounds [256 x i8], ptr %pbuf, i32 0, i32 0
  %c.storage = getelementptr inbounds [256 x i8], ptr %cbuf, i32 0, i32 0
  %p.hdl = call ptr @parent.ramp(ptr %p.storage, ptr %c.storage, ptr %result, i32 4)
  br label %drive

drive:                                            ; preds = %drive, %entry
  %0 = getelementptr inbounds { ptr, ptr }, ptr %p.hdl, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %p.hdl)
  %2 = load ptr, ptr %p.hdl, align 8
  %3 = icmp eq ptr %2, null
  br i1 %3, label %end, label %drive

end:                                              ; preds = %drive
  %4 = getelementptr inbounds { ptr, ptr }, ptr %p.hdl, i32 0, i32 1
  %5 = load ptr, ptr %4, align 8
  call fastcc void %5(ptr %p.hdl)
  ret i32 0
}

; Function Attrs: cold noreturn nounwind memory(inaccessiblemem: write)
declare void @llvm.trap() #4

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare ptr @llvm.coro.subfn.addr(ptr readonly captures(none), i8) #0

; Function Attrs: nomerge nounwind
declare token @llvm.coro.save(ptr) #5

define internal fastcc void @child.ramp.resume(ptr noundef nonnull align 8 dereferenceable(40) %hdl) {
entry.resume:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.resume
  br label %resume.0

body:                                             ; preds = %body.from.resume
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  store i32 %inc4, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 3
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc4, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.child, i32 %inc4)
  %inc = add i32 %inc4, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %CoroSave1

CoroSave:                                         ; preds = %body
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  store i1 false, ptr %index.addr5, align 1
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
    i8 0, label %resume
    i8 1, label %cleanup
  ]

resume:                                           ; preds = %AfterCoroSuspend
  br label %body.from.resume

body.from.resume:                                 ; preds = %resume
  %i.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc4 = add i32 %i.reload, 1
  br label %body

CoroSave1:                                        ; preds = %body
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroSuspend2

CoroSuspend2:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %CoroSuspend2
  br label %AfterCoroSuspend3

AfterCoroSuspend3:                                ; preds = %resume.1.landing
  switch i8 -1, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:                                             ; preds = %AfterCoroSuspend3
  call void @llvm.trap()
  unreachable

cleanup:                                          ; preds = %AfterCoroSuspend3, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend3, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @child.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(40) %hdl) {
entry.destroy:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.destroy
  %ResumeFn.addr1 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %resume.1, label %Switch

Switch:                                           ; preds = %resume.entry
  br label %resume.0

body:                                             ; preds = %body.from.resume
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  store i32 %inc4, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 3
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc4, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.child, i32 %inc4)
  %inc = add i32 %inc4, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %CoroSave1

CoroSave:                                         ; preds = %body
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  store i1 false, ptr %index.addr5, align 1
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %CoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %Switch
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %2 = phi i8 [ -1, %CoroSuspend ], [ 1, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %2, label %suspend.block [
    i8 0, label %resume
    i8 1, label %cleanup
  ]

resume:                                           ; preds = %AfterCoroSuspend
  br label %body.from.resume

body.from.resume:                                 ; preds = %resume
  %i.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc4 = add i32 %i.reload, 1
  br label %body

CoroSave1:                                        ; preds = %body
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroSuspend2

CoroSuspend2:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend2
  %3 = phi i8 [ -1, %CoroSuspend2 ], [ 1, %resume.1 ]
  br label %AfterCoroSuspend3

AfterCoroSuspend3:                                ; preds = %resume.1.landing
  switch i8 %3, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:                                             ; preds = %AfterCoroSuspend3
  call void @llvm.trap()
  unreachable

cleanup:                                          ; preds = %AfterCoroSuspend3, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend3, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @child.ramp.cleanup(ptr noundef nonnull align 8 dereferenceable(40) %hdl) {
entry.cleanup:
  br label %resume.entry

resume.entry:                                     ; preds = %entry.cleanup
  %ResumeFn.addr1 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %resume.1, label %Switch

Switch:                                           ; preds = %resume.entry
  br label %resume.0

body:                                             ; preds = %body.from.resume
  %i.spill.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  store i32 %inc4, ptr %i.spill.addr, align 4
  %max.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 3
  %max.reload = load i32, ptr %max.reload.addr, align 4
  %result.slot.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 2
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc4, ptr %result.slot.reload, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.child, i32 %inc4)
  %inc = add i32 %inc4, 1
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSave, label %CoroSave1

CoroSave:                                         ; preds = %body
  %index.addr5 = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 5
  store i1 false, ptr %index.addr5, align 1
  br label %CoroSuspend

CoroSuspend:                                      ; preds = %CoroSave
  br label %resume.0.landing

resume.0:                                         ; preds = %Switch
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %resume.0, %CoroSuspend
  %2 = phi i8 [ -1, %CoroSuspend ], [ 1, %resume.0 ]
  br label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %resume.0.landing
  switch i8 %2, label %suspend.block [
    i8 0, label %resume
    i8 1, label %cleanup
  ]

resume:                                           ; preds = %AfterCoroSuspend
  br label %body.from.resume

body.from.resume:                                 ; preds = %resume
  %i.reload.addr = getelementptr inbounds %child.ramp.Frame, ptr %hdl, i32 0, i32 4
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc4 = add i32 %i.reload, 1
  br label %body

CoroSave1:                                        ; preds = %body
  %ResumeFn.addr = getelementptr inbounds nuw %child.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroSuspend2

CoroSuspend2:                                     ; preds = %CoroSave1
  br label %resume.1.landing

resume.1:                                         ; preds = %resume.entry
  br label %resume.1.landing

resume.1.landing:                                 ; preds = %resume.1, %CoroSuspend2
  %3 = phi i8 [ -1, %CoroSuspend2 ], [ 1, %resume.1 ]
  br label %AfterCoroSuspend3

AfterCoroSuspend3:                                ; preds = %resume.1.landing
  switch i8 %3, label %suspend.block [
    i8 0, label %trap
    i8 1, label %cleanup
  ]

trap:                                             ; preds = %AfterCoroSuspend3
  call void @llvm.trap()
  unreachable

cleanup:                                          ; preds = %AfterCoroSuspend3, %AfterCoroSuspend
  br label %suspend.block

suspend.block:                                    ; preds = %cleanup, %AfterCoroSuspend3, %AfterCoroSuspend
  br label %CoroEnd

CoroEnd:                                          ; preds = %suspend.block
  ret void
}

define internal fastcc void @parent.ramp.resume(ptr noundef nonnull align 8 dereferenceable(32) %hdl) {
entry.resume:
  br label %resume.0.landing

await.loop:                                       ; preds = %resume.0.landing
  %child.hdl.reload.addr8 = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload9 = load ptr, ptr %child.hdl.reload.addr8, align 8
  %child.hdl.reload.addr4 = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload5 = load ptr, ptr %child.hdl.reload.addr4, align 8
  %0 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload5, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %child.hdl.reload9)
  %2 = load ptr, ptr %child.hdl.reload5, align 8
  %3 = icmp eq ptr %2, null
  br i1 %3, label %final.suspend, label %CoroSave

CoroSave:                                         ; preds = %await.loop
  %index.addr10 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr10, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.resume, %CoroSave
  %4 = phi i8 [ -1, %CoroSave ], [ 0, %entry.resume ]
  %cond = icmp eq i8 %4, 0
  br i1 %cond, label %await.loop, label %CoroEnd

final.suspend:                                    ; preds = %await.loop
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.parent.done)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %resume.0.landing, %final.suspend
  ret void
}

define internal fastcc void @parent.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(32) %hdl) {
entry.destroy:
  %ResumeFn.addr1 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %AfterCoroSuspend3, label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.destroy
  %cond2 = icmp eq i8 1, 1
  br i1 %cond2, label %cleanup, label %CoroEnd

AfterCoroSuspend3:                                ; preds = %entry.destroy
  %cond = icmp eq i8 1, 1
  br i1 %cond, label %cleanup, label %CoroEnd

cleanup:                                          ; preds = %resume.0.landing, %AfterCoroSuspend3
  %child.hdl.reload.addr6 = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload7 = load ptr, ptr %child.hdl.reload.addr6, align 8
  %child.hdl.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload = load ptr, ptr %child.hdl.reload.addr, align 8
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.parent.destry)
  %2 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload, i32 0, i32 1
  %3 = load ptr, ptr %2, align 8
  call fastcc void %3(ptr %child.hdl.reload7)
  br label %CoroEnd

CoroEnd:                                          ; preds = %resume.0.landing, %cleanup, %AfterCoroSuspend3
  ret void
}

define internal fastcc void @parent.ramp.cleanup(ptr noundef nonnull align 8 dereferenceable(32) %hdl) {
entry.cleanup:
  %ResumeFn.addr1 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %AfterCoroSuspend3, label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.cleanup
  %cond2 = icmp eq i8 1, 1
  br i1 %cond2, label %cleanup, label %CoroEnd

AfterCoroSuspend3:                                ; preds = %entry.cleanup
  %cond = icmp eq i8 1, 1
  br i1 %cond, label %cleanup, label %CoroEnd

cleanup:                                          ; preds = %resume.0.landing, %AfterCoroSuspend3
  %child.hdl.reload.addr6 = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload7 = load ptr, ptr %child.hdl.reload.addr6, align 8
  %child.hdl.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload = load ptr, ptr %child.hdl.reload.addr, align 8
  %p2 = call i32 (ptr, ...) @printf(ptr @.fmt.parent.destry)
  %2 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload, i32 0, i32 1
  %3 = load ptr, ptr %2, align 8
  call fastcc void %3(ptr %child.hdl.reload7)
  br label %CoroEnd

CoroEnd:                                          ; preds = %resume.0.landing, %cleanup, %AfterCoroSuspend3
  ret void
}

attributes #0 = { nocallback nofree nosync nounwind willreturn memory(argmem: read) }
attributes #1 = { nounwind }
attributes #2 = { nounwind memory(argmem: read) }
attributes #3 = { nounwind memory(argmem: readwrite) }
attributes #4 = { cold noreturn nounwind memory(inaccessiblemem: write) }
attributes #5 = { nomerge nounwind }
