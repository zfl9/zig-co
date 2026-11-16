fn b() !u32 {
    return 2;
}

export fn a() void {
    for (b()) |_| {}
}

// error
// backend=stage2
// target=native
//
// :6:11: error: type '@typeInfo(@typeInfo(@TypeOf(tmp.b)).@"fn".return_type.?).error_union.error_set!u32' is not indexable and not a range
// :6:11: note: for loop operand must be an indexable value, a range, or an iterator
// :6:11: note: an iterator declares next as 'fn (Self) ?T', 'fn (*Self) ?T' or 'fn (*const Self) ?T'
// :6:11: note: consider using 'try', 'catch', or 'if'
