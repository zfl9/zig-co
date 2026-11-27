; noalias argument vs an arbitrary pointer argument: does the store through %q
; stop the load from %p from being forwarded?
define i32 @f(ptr noalias %p, ptr %q) {
  store i32 1, ptr %p, align 4
  store i32 2, ptr %q, align 4
  %v = load i32, ptr %p, align 4
  ret i32 %v
}
