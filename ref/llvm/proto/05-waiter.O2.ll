; ModuleID = '05-waiter.ll'
source_filename = "05-waiter.ll"

@.fmt.produce = private unnamed_addr constant [22 x i8] c"[child] produce i=%d\0A\00"
@.fmt.woken = private unnamed_addr constant [26 x i8] c"[parent] woken result=%d\0A\00"
@str = private unnamed_addr constant [19 x i8] c"[child] defers run\00", align 1
@str.1 = private unnamed_addr constant [20 x i8] c"[parent] defers run\00", align 1

; Function Attrs: nofree nounwind
declare noundef i32 @printf(ptr noundef readonly captures(none), ...) local_unnamed_addr #0

define noalias noundef nonnull ptr @child.ramp(ptr %frame.storage, ptr %result.slot, ptr %waiter.slot, i32 %max) local_unnamed_addr {
body:
  store ptr @child.ramp.resume, ptr %frame.storage, align 8
  %destroy.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 8
  store ptr @child.ramp.destroy, ptr %destroy.addr, align 8
  %max.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 32
  store i32 %max, ptr %max.spill.addr, align 8
  %waiter.slot.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 24
  store ptr %waiter.slot, ptr %waiter.slot.spill.addr, align 8
  %result.slot.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 16
  store ptr %result.slot, ptr %result.slot.spill.addr, align 8
  %i.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 36
  store i32 0, ptr %i.spill.addr, align 4
  store i32 0, ptr %result.slot, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.produce, i32 0)
  %cond = icmp sgt i32 %max, 1
  br i1 %cond, label %AfterCoroSuspend, label %complete

AfterCoroSuspend:                                 ; preds = %body
  %index.addr7 = getelementptr inbounds nuw i8, ptr %frame.storage, i64 40
  store i1 false, ptr %index.addr7, align 1
  br label %AfterCoroEnd

complete:                                         ; preds = %body
  %puts = tail call i32 @puts(ptr nonnull dereferenceable(1) @str)
  %w = load ptr, ptr %waiter.slot, align 8
  %has.waiter.not = icmp eq ptr %w, null
  br i1 %has.waiter.not, label %AfterCoroSuspend5, label %wake.waiter

wake.waiter:                                      ; preds = %complete
  %0 = load ptr, ptr %w, align 8
  tail call fastcc void %0(ptr nonnull %w)
  br label %AfterCoroSuspend5

AfterCoroSuspend5:                                ; preds = %wake.waiter, %complete
  store ptr null, ptr %frame.storage, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %AfterCoroSuspend5, %AfterCoroSuspend
  ret ptr %frame.storage
}

; Function Attrs: nounwind
define noundef nonnull ptr @parent.ramp(ptr %frame.storage, ptr readonly captures(none) %child.hdl, ptr %result.slot, ptr %waiter.slot) local_unnamed_addr #1 {
PostSpill:
  store ptr @parent.ramp.resume, ptr %frame.storage, align 8
  %destroy.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 8
  store ptr @parent.ramp.destroy, ptr %destroy.addr, align 8
  %waiter.slot.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 24
  store ptr %waiter.slot, ptr %waiter.slot.spill.addr, align 8
  %result.slot.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 16
  store ptr %result.slot, ptr %result.slot.spill.addr, align 8
  %0 = load ptr, ptr %child.hdl, align 8
  %1 = icmp eq ptr %0, null
  br i1 %1, label %AfterCoroSuspend5, label %AfterCoroSuspend

AfterCoroSuspend:                                 ; preds = %PostSpill
  %index.addr6 = getelementptr inbounds nuw i8, ptr %frame.storage, i64 32
  store i1 false, ptr %index.addr6, align 1
  store ptr %frame.storage, ptr %waiter.slot, align 8
  br label %AfterCoroEnd

AfterCoroSuspend5:                                ; preds = %PostSpill
  %v = load i32, ptr %result.slot, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.woken, i32 %v)
  %puts = tail call i32 @puts(ptr nonnull dereferenceable(1) @str.1)
  store ptr null, ptr %frame.storage, align 8
  br label %AfterCoroEnd

AfterCoroEnd:                                     ; preds = %AfterCoroSuspend5, %AfterCoroSuspend
  ret ptr %frame.storage
}

define noundef i32 @main() local_unnamed_addr {
drivethread-pre-split.split.preheader:
  %pbuf = alloca [256 x i8], align 32
  %result = alloca i32, align 4
  %waiter = alloca ptr, align 8
  store ptr null, ptr %waiter, align 8
  store i32 0, ptr %result, align 4
  %p1.i = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.produce, i32 0)
  store ptr @parent.ramp.resume, ptr %pbuf, align 32
  %destroy.addr.i3 = getelementptr inbounds nuw i8, ptr %pbuf, i64 8
  store ptr @parent.ramp.destroy, ptr %destroy.addr.i3, align 8
  %waiter.slot.spill.addr.i4 = getelementptr inbounds nuw i8, ptr %pbuf, i64 24
  store ptr %waiter, ptr %waiter.slot.spill.addr.i4, align 8
  %result.slot.spill.addr.i5 = getelementptr inbounds nuw i8, ptr %pbuf, i64 16
  store ptr %result, ptr %result.slot.spill.addr.i5, align 16
  %index.addr6.i = getelementptr inbounds nuw i8, ptr %pbuf, i64 32
  store i1 false, ptr %index.addr6.i, align 32
  store ptr %pbuf, ptr %waiter, align 8
  store i32 1, ptr %result, align 4
  %p1.i8.peel = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.produce, i32 1)
  %.pr.peel = load ptr, ptr %pbuf, align 32
  %0 = icmp eq ptr %.pr.peel, null
  br i1 %0, label %end, label %drivethread-pre-split.split

drivethread-pre-split.split:                      ; preds = %drivethread-pre-split.split.preheader, %child.ramp.resume.exit
  %i.reload.i = phi i32 [ %inc6.i, %child.ramp.resume.exit ], [ 1, %drivethread-pre-split.split.preheader ]
  %1 = phi i1 [ true, %child.ramp.resume.exit ], [ false, %drivethread-pre-split.split.preheader ]
  br i1 %1, label %drive, label %fire

drive:                                            ; preds = %drivethread-pre-split.split, %drive
  br label %drive

fire:                                             ; preds = %drivethread-pre-split.split
  %inc6.i = add nuw nsw i32 %i.reload.i, 1
  store i32 %inc6.i, ptr %result, align 4
  %p1.i8 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.produce, i32 %inc6.i)
  %puts.i = call i32 @puts(ptr nonnull dereferenceable(1) @str)
  %w.i = load ptr, ptr %waiter, align 8
  %has.waiter.not.i = icmp eq ptr %w.i, null
  br i1 %has.waiter.not.i, label %child.ramp.resume.exit, label %wake.waiter.i

wake.waiter.i:                                    ; preds = %fire
  %2 = load ptr, ptr %w.i, align 8
  call fastcc void %2(ptr nonnull %w.i)
  br label %child.ramp.resume.exit

child.ramp.resume.exit:                           ; preds = %fire, %wake.waiter.i
  %.pr = load ptr, ptr %pbuf, align 32
  %3 = icmp eq ptr %.pr, null
  br i1 %3, label %end, label %drivethread-pre-split.split, !llvm.loop !0

end:                                              ; preds = %child.ramp.resume.exit, %drivethread-pre-split.split.preheader
  ret i32 0
}

; Function Attrs: nofree nounwind
declare noundef i32 @puts(ptr noundef readonly captures(none)) local_unnamed_addr #0

define internal fastcc void @child.ramp.resume(ptr noundef nonnull align 8 captures(none) dereferenceable(48) %hdl) {
resume.0:
  %i.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 36
  %max.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 32
  %result.slot.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 16
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %inc6 = add nuw nsw i32 %i.reload, 1
  store i32 %inc6, ptr %i.reload.addr, align 4
  %max.reload = load i32, ptr %max.reload.addr, align 8
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  store i32 %inc6, ptr %result.slot.reload, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.produce, i32 %inc6)
  %inc = add nuw nsw i32 %i.reload, 2
  %cond = icmp slt i32 %inc, %max.reload
  br i1 %cond, label %CoroSuspend, label %complete

CoroSuspend:                                      ; preds = %resume.0
  %index.addr7 = getelementptr inbounds nuw i8, ptr %hdl, i64 40
  store i1 false, ptr %index.addr7, align 8
  br label %CoroEnd

complete:                                         ; preds = %resume.0
  %waiter.slot.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 24
  %waiter.slot.reload = load ptr, ptr %waiter.slot.reload.addr, align 8
  %puts = tail call i32 @puts(ptr nonnull dereferenceable(1) @str)
  %w = load ptr, ptr %waiter.slot.reload, align 8
  %has.waiter.not = icmp eq ptr %w, null
  br i1 %has.waiter.not, label %AfterCoroSuspend5, label %wake.waiter

wake.waiter:                                      ; preds = %complete
  %0 = load ptr, ptr %w, align 8
  tail call fastcc void %0(ptr nonnull %w)
  br label %AfterCoroSuspend5

AfterCoroSuspend5:                                ; preds = %wake.waiter, %complete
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
define internal fastcc void @parent.ramp.resume(ptr noundef nonnull align 8 captures(none) dereferenceable(40) initializes((0, 8)) %hdl) #0 {
CoroEnd:
  %result.slot.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 16
  %result.slot.reload = load ptr, ptr %result.slot.reload.addr, align 8
  %v = load i32, ptr %result.slot.reload, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.woken, i32 %v)
  %puts = tail call i32 @puts(ptr nonnull dereferenceable(1) @str.1)
  store ptr null, ptr %hdl, align 8
  ret void
}

; Function Attrs: mustprogress nofree norecurse nosync nounwind willreturn memory(none)
define internal fastcc void @parent.ramp.destroy(ptr nonnull readnone align 8 captures(none) %hdl) #2 {
resume.entry:
  ret void
}

attributes #0 = { nofree nounwind }
attributes #1 = { nounwind }
attributes #2 = { mustprogress nofree norecurse nosync nounwind willreturn memory(none) }

!0 = distinct !{!0, !1}
!1 = !{!"llvm.loop.peeled.count", i32 1}
