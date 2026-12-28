// A struct field default value references an ordinary function containing `@resume`, and the
// struct is instantiated without any zfn declaration in the compilation. Resolving the default
// reaches the function body; Sema must have published `std.co.DriveStatus` with the task types
// before lowering that body, otherwise the ordinary `@resume` expansion fails with
// `drive-status-missing`. The runtime check only observes that the field default stayed bound to
// the referenced function.
const Req = struct {
    callback: *const fn (*@Task()) void = on_req_done,
};

fn on_req_done(task: *@Task()) void {
    @resume(task, {});
}

pub fn main() void {
    const req: Req = .{};
    if (req.callback != &on_req_done) @panic("field default did not resolve to on_req_done");
}
