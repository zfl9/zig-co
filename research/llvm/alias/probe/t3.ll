; same shape but a call in between (unknown memory effects)
declare void @g(ptr)
define i32 @f(ptr noalias %p, ptr %slot) {
  store i32 1, ptr %p, align 4
  %q = load ptr, ptr %slot, align 8
  call void @g(ptr %q)
  %v = load i32, ptr %p, align 4
  ret i32 %v
}
