; ModuleID = '01-basic.ll'
source_filename = "01-basic.ll"

@.fmt.suspend = private unnamed_addr constant [21 x i8] c"[coro] suspend i=%d\0A\00"
@.fmt.destroy = private unnamed_addr constant [21 x i8] c"[coro] destroy i=%d\0A\00"
@.fmt.free = private unnamed_addr constant [24 x i8] c"[coro] coro.free -> %p\0A\00"
@.fmt.hdl = private unnamed_addr constant [29 x i8] c"[main] storage=%p handle=%p\0A\00"

; Function Attrs: nofree nounwind
declare noundef i32 @printf(ptr noundef readonly captures(none), ...) local_unnamed_addr #0

; Function Attrs: nounwind
define noalias noundef nonnull ptr @counter.ramp(ptr %frame.storage, i32 %start, i32 %limit) local_unnamed_addr #1 {
AfterCoroEnd:
  store ptr @counter.ramp.resume, ptr %frame.storage, align 8
  %destroy.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 8
  store ptr @counter.ramp.destroy, ptr %destroy.addr, align 8
  %limit.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 16
  store i32 %limit, ptr %limit.spill.addr, align 8
  %i.spill.addr = getelementptr inbounds nuw i8, ptr %frame.storage, i64 20
  store i32 %start, ptr %i.spill.addr, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.suspend, i32 %start)
  %index.addr9 = getelementptr inbounds nuw i8, ptr %frame.storage, i64 24
  store i1 false, ptr %index.addr9, align 8
  ret ptr %frame.storage
}

; Function Attrs: nounwind
define noundef i32 @main() local_unnamed_addr #1 {
entry:
  %buf = alloca [256 x i8], align 32
  store ptr @counter.ramp.resume, ptr %buf, align 32
  %destroy.addr.i = getelementptr inbounds nuw i8, ptr %buf, i64 8
  store ptr @counter.ramp.destroy, ptr %destroy.addr.i, align 8
  %limit.spill.addr.i = getelementptr inbounds nuw i8, ptr %buf, i64 16
  store i32 13, ptr %limit.spill.addr.i, align 16
  %i.spill.addr.i = getelementptr inbounds nuw i8, ptr %buf, i64 20
  store i32 10, ptr %i.spill.addr.i, align 4
  %p1.i = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.suspend, i32 10)
  %index.addr9.i = getelementptr inbounds nuw i8, ptr %buf, i64 24
  store i1 false, ptr %index.addr9.i, align 8
  %p = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.hdl, ptr nonnull %buf, ptr nonnull %buf)
  %i.reload8.i = load i32, ptr %i.spill.addr.i, align 4
  %limit.reload.i = load i32, ptr %limit.spill.addr.i, align 16
  %inc.i = add i32 %i.reload8.i, 1
  %cond.i = icmp slt i32 %inc.i, %limit.reload.i
  br i1 %cond.i, label %CoroSuspend.i, label %cleanup.i

CoroSuspend.i:                                    ; preds = %entry
  store i32 %inc.i, ptr %i.spill.addr.i, align 4
  %p1.i2 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.suspend, i32 %inc.i)
  store i1 false, ptr %index.addr9.i, align 8
  br label %counter.ramp.resume.exit

cleanup.i:                                        ; preds = %entry
  %p3.i = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.free, ptr nonnull align 8 dereferenceable(32) %buf)
  br label %counter.ramp.resume.exit

counter.ramp.resume.exit:                         ; preds = %CoroSuspend.i, %cleanup.i
  %i.reload8.i5 = load i32, ptr %i.spill.addr.i, align 4
  %limit.reload.i6 = load i32, ptr %limit.spill.addr.i, align 16
  %inc.i7 = add i32 %i.reload8.i5, 1
  %cond.i8 = icmp slt i32 %inc.i7, %limit.reload.i6
  br i1 %cond.i8, label %CoroSuspend.i11, label %cleanup.i9

CoroSuspend.i11:                                  ; preds = %counter.ramp.resume.exit
  store i32 %inc.i7, ptr %i.spill.addr.i, align 4
  %p1.i13 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.suspend, i32 %inc.i7)
  store i1 false, ptr %index.addr9.i, align 8
  br label %counter.ramp.resume.exit14

cleanup.i9:                                       ; preds = %counter.ramp.resume.exit
  %p3.i10 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.free, ptr nonnull align 8 dereferenceable(32) %buf)
  br label %counter.ramp.resume.exit14

counter.ramp.resume.exit14:                       ; preds = %CoroSuspend.i11, %cleanup.i9
  %i.reload8.i17 = load i32, ptr %i.spill.addr.i, align 4
  %limit.reload.i18 = load i32, ptr %limit.spill.addr.i, align 16
  %inc.i19 = add i32 %i.reload8.i17, 1
  %cond.i20 = icmp slt i32 %inc.i19, %limit.reload.i18
  br i1 %cond.i20, label %CoroSuspend.i23, label %cleanup.i21

CoroSuspend.i23:                                  ; preds = %counter.ramp.resume.exit14
  store i32 %inc.i19, ptr %i.spill.addr.i, align 4
  %p1.i25 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.suspend, i32 %inc.i19)
  store i1 false, ptr %index.addr9.i, align 8
  br label %counter.ramp.resume.exit26

cleanup.i21:                                      ; preds = %counter.ramp.resume.exit14
  %p3.i22 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.free, ptr nonnull align 8 dereferenceable(32) %buf)
  br label %counter.ramp.resume.exit26

counter.ramp.resume.exit26:                       ; preds = %CoroSuspend.i23, %cleanup.i21
  %i.reload.i = load i32, ptr %i.spill.addr.i, align 4
  %p2.i = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.destroy, i32 %i.reload.i)
  %p3.i27 = call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.free, ptr nonnull align 8 dereferenceable(32) %buf)
  ret i32 0
}

; Function Attrs: nofree nounwind
define internal fastcc void @counter.ramp.resume(ptr noundef nonnull align 8 dereferenceable(32) %hdl) #0 {
resume.0:
  %i.reload.addr7 = getelementptr inbounds nuw i8, ptr %hdl, i64 20
  %limit.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 16
  %i.reload8 = load i32, ptr %i.reload.addr7, align 4
  %limit.reload = load i32, ptr %limit.reload.addr, align 8
  %inc = add i32 %i.reload8, 1
  %cond = icmp slt i32 %inc, %limit.reload
  br i1 %cond, label %CoroSuspend, label %cleanup

CoroSuspend:                                      ; preds = %resume.0
  %index.addr9 = getelementptr inbounds nuw i8, ptr %hdl, i64 24
  store i32 %inc, ptr %i.reload.addr7, align 4
  %p1 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.suspend, i32 %inc)
  store i1 false, ptr %index.addr9, align 8
  br label %CoroEnd

cleanup:                                          ; preds = %resume.0
  %p3 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.free, ptr nonnull %hdl)
  br label %CoroEnd

CoroEnd:                                          ; preds = %CoroSuspend, %cleanup
  ret void
}

; Function Attrs: nofree nounwind
define internal fastcc void @counter.ramp.destroy(ptr noundef nonnull align 8 dereferenceable(32) %hdl) #0 {
resume.0:
  %i.reload.addr = getelementptr inbounds nuw i8, ptr %hdl, i64 20
  %i.reload = load i32, ptr %i.reload.addr, align 4
  %p2 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.destroy, i32 %i.reload)
  %p3 = tail call i32 (ptr, ...) @printf(ptr nonnull dereferenceable(1) @.fmt.free, ptr nonnull %hdl)
  ret void
}

attributes #0 = { nofree nounwind }
attributes #1 = { nounwind }
