; ModuleID = '04-await.ll'
source_filename = "04-await.ll"

@.fmt.child = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@str = private unnamed_addr constant [20 x i8] c"[parent] child done\00", align 1
@str.1 = private unnamed_addr constant [29 x i8] c"[parent] destroy (child too)\00", align 1

; Function Attrs: nofree nounwind
declare noundef i32 @printf(ptr noundef readonly captures(none), ...) local_unnamed_addr #0

; Function Attrs: nounwind
define noalias noundef nonnull ptr @child.ramp(ptr %frame.storage, ptr %result.slot, i32 %max) local_unnamed_addr #1 {
body:
  store ptr @child.ramp.resume, ptr %frame.storage, align 8
  %destroy.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 8
  store ptr @child.ramp.destroy, ptr %destroy.addr, align 8
  %max.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 24
  store i32 %max, ptr %max.spill.addr, align 8
  %result.slot.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 16
  store ptr %result.slot, ptr %result.slot.spill.addr, align 8
  %i.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 28
  store i32 0, ptr %i.spill.addr, align 4
  store i32 0, ptr %result.slot, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 0)
  %cond = icmp sgt i32 %max, 1
  br i1 %cond, label %AfterCoroSuspend, label %AfterCoroSuspend5

AfterCoroSuspend:                                 ; preds = %body
  %index.addr7 = getelementptr inbounds nuw i8, ptr %frame.storage, i64 32
  store i1 false, ptr %index.addr7, align 1
  br label %AfterCoroEnd

AfterCoroSuspend5:                                ; preds = %body
  store ptr null, ptr %frame.storage, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %AfterCoroSuspend5, %AfterCoroSuspend
  ret ptr %frame.storage
}

; Function Attrs: nounwind
define noalias noundef nonnull ptr @parent.ramp(ptr %frame.storage, ptr %child.storage, ptr %result.slot, i32 %max) local_unnamed_addr #1 {
PostSpill:
  store ptr @parent.ramp.resume, ptr %frame.storage, align 8
  %destroy.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 8
  store ptr @parent.ramp.destroy, ptr %destroy.addr, align 8
  %hdl.i.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 16
  store ptr %child.storage, ptr %hdl.i.spill.addr, align 8
  store ptr @child.ramp.resume, ptr %child.storage, align 8
  %destroy.addr.i = getelementptr inbounds nuw i8, ptr %child.storage, i64 8
  store ptr @child.ramp.destroy, ptr %destroy.addr.i, align 8
  %max.spill.addr.i = getelementptr inbounds nuw i8, ptr %child.storage, i64 24
  store i32 %max, ptr %max.spill.addr.i, align 8
  %result.slot.spill.addr.i = getelementptr inbounds nuw i8, ptr %child.storage, i64 16
  store ptr %result.slot, ptr %result.slot.spill.addr.i, align 8
  %i.spill.addr.i = getelementptr inbounds nuw i8, ptr %child.storage, i64 28
  store i32 0, ptr %i.spill.addr.i, align 4
  store i32 0, ptr %result.slot, align 4
  %p1.i = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 0)
  %cond.i = icmp sgt i32 %max, 1
  br i1 %cond.i, label %AfterCoroSuspend.i, label %AfterCoroSuspend5.i

AfterCoroSuspend.i:                               ; preds = %PostSpill
  %index.addr7.i = getelementptr inbounds nuw i8, ptr %child.storage, i64 32
  store i1 false, ptr %index.addr7.i, align 1
  br label %await.loop

AfterCoroSuspend5.i:                              ; preds = %PostSpill
  store ptr null, ptr %child.storage, align 8
  br label %await.loop

await.loop:                                       ; preds = %AfterCoroSuspend5.i, %AfterCoroSuspend.i
  %i.reload.i = load i32, ptr %i.spill.addr.i, align 4
  %inc6.i = add nuw nsw i32 %i.reload.i, 1
  store i32 %inc6.i, ptr %i.spill.addr.i, align 4
  %max.reload.i = load i32, ptr %max.spill.addr.i, align 4
  %result.slot.reload.i = load ptr, ptr %result.slot.spill.addr.i, align 8
  store i32 %inc6.i, ptr %result.slot.reload.i, align 4
  %p1.i6 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 %inc6.i)
  %inc.i = add nuw nsw i32 %i.reload.i, 2
  %cond.i7 = icmp slt i32 %inc.i, %max.reload.i
  br i1 %cond.i7, label %child.ramp.resume.exit, label %child.ramp.resume.exit.thread

child.ramp.resume.exit.thread:                    ; preds = %await.loop
  store ptr null, ptr %child.storage, align 8
  br label %AfterCoroSuspend4

child.ramp.resume.exit:                           ; preds = %await.loop
  %index.addr7.i9 = getelementptr inbounds nuw i8, ptr %child.storage, i64 32
  store i1 false, ptr %index.addr7.i9, align 1
  %.pr = load ptr, ptr %child.storage, align 8
  %0 = icmp eq ptr %.pr, null
  br i1 %0, label %AfterCoroSuspend4, label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %child.ramp.resume.exit
  %index.addr5 = getelementptr inbounds nuw i8, ptr %frame.storage, i64 24
  store i1 false, ptr %index.addr5, align 1
  br label %AfterCoroEnd

AfterCoroSuspend4:                                ; preds = %child.ramp.resume.exit.thread, %child.ramp.resume.exit
  %puts = tail call i32 @puts(ptr nonnull dereferenceable(1) @str)
  store ptr null, ptr %frame.storage, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %AfterCoroSuspend4, %AfterCoroSuspend
  ret ptr %frame.storage
}

; Function Attrs: nounwind
define noundef i32 @main() local_unnamed_addr #1 {
entry:
  %p1.i.i = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 0)
  %p1.i6.i = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 1)
  br label %drive

drive:                                            ; preds = %drive, %entry
  %i.reload.i.i215 = phi i32 [ 1, %entry ], [ %inc6.i.i3, %drive ]
  %inc6.i.i3 = add nuw nsw i32 %i.reload.i.i215, 1
  %p1.i.i6 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 %inc6.i.i3)
  %cond.i.i = icmp samesign ugt i32 %i.reload.i.i215, 1
  br i1 %cond.i.i, label %parent.ramp.resume.exit.thread, label %drive

parent.ramp.resume.exit.thread:                   ; preds = %drive
  %puts.i10 = tail call i32 @puts(ptr nonnull dereferenceable(1) @str)
  %puts1.i = tail call i32 @puts(ptr nonnull dereferenceable(1) @str.1)
  ret i32 0
}

; Function Attrs: nofree nounwind
declare noundef i32 @puts(ptr noundef readonly captures(none)) local_unnamed_addr #0

; Function Attrs: nofree nounwind
define internal fastcc void @child.ramp.resume(ptr noundef nonnull align 8 captures(none) dereferenceable(40) %hdl) #0 {
resume.0:
  %i.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 28
  %max.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 24
  %result.slot.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 16
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc6 = add nuw nsw i32 %i.reload, 1
  store i32 %inc6, ptr %i.reload.addr, align 4
  %max.reload = load i32, ptr %max.reload.addr, align 8
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc6, ptr %result.slot.reload, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 %inc6)
  %inc = add nuw nsw i32 %i.reload, 2
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSuspend, label %AfterCoroSuspend5

CoroSuspend:                                      ; preds = %resume.0
  %index.addr7 = getelementptr inbounds nuw i8, ptr %hdl, i64 32
  store i1 false, ptr %index.addr7, align 8
  br label %CoroEnd

AfterCoroSuspend5:                                ; preds = %resume.0
  store ptr null, ptr %hdl, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %CoroSuspend, %AfterCoroSuspend5
  ret void
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define internal fastcc void @child.ramp.destroy(ptr nonnull readnone align 8 captures(none) %hdl) #2 {
resume.entry:
  ret void
}

; Function Attrs: nofree nounwind
define internal fastcc void @parent.ramp.resume(ptr noundef nonnull align 8 captures(none) dereferenceable(32) %hdl) #0 {
resume.0:
  %hdl.i.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 16
  %index.addr5 = getelementptr inbounds nuw i8, ptr %hdl, i64 24
  %hdl.i.reload = load ptr, ptr %hdl.i.reload.addr, align 8
  %i.reload.addr.i = getelementptr inbounds nuw i8, ptr %hdl.i.reload, i64 28
  %max.reload.addr.i = getelementptr inbounds nuw i8, ptr %hdl.i.reload, i64 24
  %result.slot.reload.addr.i = getelementptr inbounds nuw i8, ptr %hdl.i.reload, i64 16
  %i.reload.i = load i32, ptr %i.reload.addr.i, align 4
  %inc6.i = add nuw nsw i32 %i.reload.i, 1
  store i32 %inc6.i, ptr %i.reload.addr.i, align 4
  %max.reload.i = load i32, ptr %max.reload.addr.i, align 4
  %result.slot.reload.i = load ptr, ptr %result.slot.reload.addr.i, align 8
  store i32 %inc6.i, ptr %result.slot.reload.i, align 4
  %p1.i = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.child, i32 %inc6.i)
  %inc.i = add nuw nsw i32 %i.reload.i, 2
  %cond.i = icmp slt i32 %inc.i, %max.reload.i
  br i1 %cond.i, label %child.ramp.resume.exit, label %child.ramp.resume.exit.thread

child.ramp.resume.exit.thread:                    ; preds = %resume.0
  store ptr null, ptr %hdl.i.reload, align 8
  br label %AfterCoroSuspend4

child.ramp.resume.exit:                           ; preds = %resume.0
  %index.addr7.i = getelementptr inbounds nuw i8, ptr %hdl.i.reload, i64 32
  store i1 false, ptr %index.addr7.i, align 1
  %.pr = load ptr, ptr %hdl.i.reload, align 8
  %0 = icmp eq ptr %.pr, null
  br i1 %0, label %AfterCoroSuspend4, label %CoroSuspend

CoroSuspend:                                      ; preds = %child.ramp.resume.exit
  store i1 false, ptr %index.addr5, align 8
  br label %CoroEnd

AfterCoroSuspend4:                                ; preds = %child.ramp.resume.exit, %child.ramp.resume.exit.thread
  %puts = tail call i32 @puts(ptr nonnull dereferenceable(1) @str)
  store ptr null, ptr %hdl, align 8
  br label %CoroEnd

CoroEnd:                                          ; preds = %CoroSuspend, %AfterCoroSuspend4
  ret void
}

; Function Attrs: nofree nounwind
define internal fastcc void @parent.ramp.destroy(ptr nonnull readnone align 8 captures(none) %hdl) #0 {
resume.entry:
  %puts1 = tail call i32 @puts(ptr nonnull dereferenceable(1) @str.1)
  ret void
}

attributes #0 = { nofree nounwind }
attributes #1 = { nounwind }
attributes #2 = { mustprogress nofree norecurse nosync nounwind willreturn memory(none) }
