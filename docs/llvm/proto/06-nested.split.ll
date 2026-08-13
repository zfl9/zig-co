; ModuleID = '06-nested.ll'
source_filename = "06-nested.ll"

%child.ramp.Frame = type { ptr, ptr, ptr, i32, i32, i1 }
%parent.ramp.Frame = type { ptr, ptr, ptr, i1, %ChildFrame }
%ChildFrame = type { [256 x i8], i32, ptr }

@.fmt.produce = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.result = private unnamed_addr constant [20 x i8] c"[parent] result=%d\0A\00"
@child.ramp.resumers = private constant [3 x ptr] [ptr @child.ramp.resume, ptr @child.ramp.destroy, ptr @child.ramp.cleanup]
@parent.ramp.resumers = private constant [3 x ptr] [ptr @parent.ramp.resume, ptr @parent.ramp.destroy, ptr @parent.ramp.cleanup]

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare token @llvm.coro.id(i32, ptr readnone, ptr readonly captures(none), ptr) #0

; Function Attrs: nounwind
declare ptr @llvm.coro.begin(token, ptr writeonly) #1

; Function Attrs: nounwind
declare i8 @llvm.coro.suspend(token, i1) #1

; Function Attrs: nounwind
declare void @llvm.coro.end(ptr, i1, token) #1

declare void @llvm.coro.resume(ptr)

declare void @llvm.coro.destroy(ptr)

; Function Attrs: nounwind memory(argmem: readwrite)
declare i1 @llvm.coro.done(ptr readonly captures(none)) #2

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
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 0)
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

define ptr @parent.ramp(ptr %frame.storage) {
entry:
  %resume.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr @parent.ramp.resume, ptr %resume.addr, align 8
  %destroy.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 1
  store ptr @parent.ramp.destroy, ptr %destroy.addr, align 8
  %cf.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 4
  %cf = alloca %ChildFrame, align 32
  %c.storage = getelementptr inbounds %ChildFrame, ptr %cf.reload.addr, i32 0, i32 0, i32 0
  %c.result = getelementptr inbounds %ChildFrame, ptr %cf.reload.addr, i32 0, i32 1
  %child.hdl = call ptr @child.ramp(ptr %c.storage, ptr %c.result, i32 3)
  %child.hdl.spill.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  store ptr %child.hdl, ptr %child.hdl.spill.addr, align 8
  %child.hdl.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 2
  %child.hdl.reload = load ptr, ptr %child.hdl.reload.addr, align 8
  %0 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %child.hdl.reload)
  %2 = load ptr, ptr %child.hdl.reload, align 8
  %3 = icmp eq ptr %2, null
  br i1 %3, label %read.result, label %CoroSave

CoroSave:                                         ; preds = %entry
  %index.addr5 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 3
  store i1 false, ptr %index.addr5, align 1
  br label %AfterCoroEnd

read.result:                                      ; preds = %entry
  %c.result4 = getelementptr inbounds %ChildFrame, ptr %cf.reload.addr, i32 0, i32 1
  %v = load i32, ptr %c.result4, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.result, i32 %v)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %frame.storage, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %read.result, %CoroSave
  ret ptr %frame.storage
}

define i32 @main() {
entry:
  %pbuf = alloca [256 x i8], align 32
  %p.storage = getelementptr inbounds [256 x i8], ptr %pbuf, i32 0, i32 0
  %p.hdl = call ptr @parent.ramp(ptr %p.storage)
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
declare void @llvm.trap() #3

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare ptr @llvm.coro.subfn.addr(ptr readonly captures(none), i8) #0

; Function Attrs: nomerge nounwind
declare token @llvm.coro.save(ptr) #4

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
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %inc4)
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
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %inc4)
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
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.produce, i32 %inc4)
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

define internal fastcc void @parent.ramp.resume(ptr noundef nonnull align 32 dereferenceable(320) %hdl) {
entry.resume:
  %cf.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 4
  br label %resume.0.landing

await.loop:                                       ; preds = %resume.0.landing
  %child.hdl.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload = load ptr, ptr %child.hdl.reload.addr, align 8
  %0 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload, i32 0, i32 0
  %1 = load ptr, ptr %0, align 8
  call fastcc void %1(ptr %child.hdl.reload)
  %2 = load ptr, ptr %child.hdl.reload, align 8
  %3 = icmp eq ptr %2, null
  br i1 %3, label %read.result, label %CoroSave

CoroSave:                                         ; preds = %await.loop
  %index.addr5 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr5, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.resume, %CoroSave
  %4 = phi i8 [ -1, %CoroSave ], [ 0, %entry.resume ]
  %cond = icmp eq i8 %4, 0
  br i1 %cond, label %await.loop, label %CoroEnd

read.result:                                      ; preds = %await.loop
  %c.result4 = getelementptr inbounds %ChildFrame, ptr %cf.reload.addr, i32 0, i32 1
  %v = load i32, ptr %c.result4, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.result, i32 %v)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %resume.0.landing, %read.result
  ret void
}

define internal fastcc void @parent.ramp.destroy(ptr noundef nonnull align 32 dereferenceable(320) %hdl) {
entry.destroy:
  %cf.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 4
  %ResumeFn.addr1 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %CoroEnd, label %resume.0.landing

await.loop:                                       ; preds = %resume.0.landing
  %child.hdl.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload = load ptr, ptr %child.hdl.reload.addr, align 8
  %2 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload, i32 0, i32 0
  %3 = load ptr, ptr %2, align 8
  call fastcc void %3(ptr %child.hdl.reload)
  %4 = load ptr, ptr %child.hdl.reload, align 8
  %5 = icmp eq ptr %4, null
  br i1 %5, label %read.result, label %CoroSave

CoroSave:                                         ; preds = %await.loop
  %index.addr5 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr5, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.destroy, %CoroSave
  %6 = phi i8 [ -1, %CoroSave ], [ 1, %entry.destroy ]
  %cond2 = icmp eq i8 %6, 0
  br i1 %cond2, label %await.loop, label %CoroEnd

read.result:                                      ; preds = %await.loop
  %c.result4 = getelementptr inbounds %ChildFrame, ptr %cf.reload.addr, i32 0, i32 1
  %v = load i32, ptr %c.result4, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.result, i32 %v)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %entry.destroy, %read.result, %resume.0.landing
  ret void
}

define internal fastcc void @parent.ramp.cleanup(ptr noundef nonnull align 32 dereferenceable(320) %hdl) {
entry.cleanup:
  %cf.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 4
  %ResumeFn.addr1 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  %0 = load ptr, ptr %ResumeFn.addr1, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %CoroEnd, label %resume.0.landing

await.loop:                                       ; preds = %resume.0.landing
  %child.hdl.reload.addr = getelementptr inbounds %parent.ramp.Frame, ptr %hdl, i32 0, i32 2
  %child.hdl.reload = load ptr, ptr %child.hdl.reload.addr, align 8
  %2 = getelementptr inbounds { ptr, ptr }, ptr %child.hdl.reload, i32 0, i32 0
  %3 = load ptr, ptr %2, align 8
  call fastcc void %3(ptr %child.hdl.reload)
  %4 = load ptr, ptr %child.hdl.reload, align 8
  %5 = icmp eq ptr %4, null
  br i1 %5, label %read.result, label %CoroSave

CoroSave:                                         ; preds = %await.loop
  %index.addr5 = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 3
  store i1 false, ptr %index.addr5, align 1
  br label %resume.0.landing

resume.0.landing:                                 ; preds = %entry.cleanup, %CoroSave
  %6 = phi i8 [ -1, %CoroSave ], [ 1, %entry.cleanup ]
  %cond2 = icmp eq i8 %6, 0
  br i1 %cond2, label %await.loop, label %CoroEnd

read.result:                                      ; preds = %await.loop
  %c.result4 = getelementptr inbounds %ChildFrame, ptr %cf.reload.addr, i32 0, i32 1
  %v = load i32, ptr %c.result4, align 4
  %p1 = call i32 (ptr, ...) @printf(ptr @.fmt.result, i32 %v)
  %ResumeFn.addr = getelementptr inbounds nuw %parent.ramp.Frame, ptr %hdl, i32 0, i32 0
  store ptr null, ptr %ResumeFn.addr, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %entry.cleanup, %read.result, %resume.0.landing
  ret void
}

attributes #0 = { nocallback nofree nosync nounwind willreturn memory(argmem: read) }
attributes #1 = { nounwind }
attributes #2 = { nounwind memory(argmem: readwrite) }
attributes #3 = { cold noreturn nounwind memory(inaccessiblemem: write) }
attributes #4 = { nomerge nounwind }
