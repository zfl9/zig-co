// V62: method call 接收者跨段新鲜化——`c.bump(z_call leaf(5))` 的 bound_arg
// 在 zirCall 期提前解析（挂起前）；resume 重放时用刷新 inst_map 现解析
// obj_ptr（Ref→Index 需 toIndex() 减 ref_start_index 偏移）+ 重放 fieldCallBind。
// 同时覆盖 F5 struct_init_empty 静态类型推导：var c = C{} 提升进帧。
const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
const C = struct {
    n: u32 = 0,
    fn bump(self: *C, x: u32) u32 { self.n += x; return self.n; }
};
z_fn worker() u32 {
    var c = C{};
    const r1 = c.bump(z_call leaf(5));
    return r1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) @panic("want 5");
}
