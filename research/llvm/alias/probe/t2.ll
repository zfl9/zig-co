; noalias argument vs a pointer loaded out of memory: the value may be a copy of
; %p, so the contract says the callee may not do this. Does LLVM still forward?
define i32 @f(ptr noalias %p, ptr %slot) {
  store i32 1, ptr %p, align 4
  %q = load ptr, ptr %slot, align 8
  store i32 2, ptr %q, align 4
  %v = load i32, ptr %p, align 4
  ret i32 %v
}
