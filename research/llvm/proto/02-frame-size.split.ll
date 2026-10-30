; ModuleID = '02-frame-size.ll'
source_filename = "02-frame-size.ll"

@counter.align = global i64 0

; Function Attrs: nocallback nofree nosync nounwind willreturn memory(argmem: read)
declare token @llvm.coro.id(i32, ptr readnone, ptr readonly captures(none), ptr) #0

; Function Attrs: nounwind
declare ptr @llvm.coro.begin(token, ptr writeonly) #1

; Function Attrs: nounwind
declare void @llvm.coro.end(ptr, i1, token) #1

; Function Attrs: nounwind memory(none)
declare i64 @llvm.coro.size.i64() #2

; Function Attrs: nounwind memory(none)
declare i64 @llvm.coro.align.i64() #2

define i64 @counter.frame.size() {
entry:
  %dummy = alloca [256 x i8], align 32
  %storage = getelementptr inbounds [256 x i8], ptr %dummy, i32 0, i32 0
  store i64 8, ptr @counter.align, align 4
  ret i64 24
}

attributes #0 = { nocallback nofree nosync nounwind willreturn memory(argmem: read) }
attributes #1 = { nounwind }
attributes #2 = { nounwind memory(none) }
