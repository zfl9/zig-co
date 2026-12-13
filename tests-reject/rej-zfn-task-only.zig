// error: zfn must contain zcall, zfor or @yield
// `@task()` reads the hidden task parameter: it is an ABI access, not a suspension point. A body
// whose only z construct is this read still has no element the shape scan accepts.
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn task_only() u32 {
    _ = @task();
    return 1;
}

pub fn main() void {}
