//! Baseline fixture for the source index: one file that reaches every field the tool emits.
//!
//! The tool parses rather than compiles, so this file only has to parse; it is written as
//! plausible Zig anyway, because a fixture nobody can read as Zig stops being a useful example
//! of what the index accepts.

const Slot = enum {
    /// A free slot, available for reuse.
    ///
    /// The second paragraph pins the whole documentation block, not just its first line.
    free,
    busy,
};

const Config = struct {
    /// A member declaration: a named constant written directly in the container body, which an
    /// anchor can name (`Config.fallback_name`) but no field or function fact reaches.
    const fallback_name: []const u8 = "unnamed";

    name: []const u8,
    slots: []Slot,
};

/// Report how many slots are busy and how much of the name the cursor reaches.
pub fn survey(config: Config, cursor: usize) usize {
    var busy: usize = 0;
    for (config.slots, 0..) |slot, index| {
        if (slot == .busy) busy += 1 + index;
    }
    const head = config.name[0..@min(config.name.len, cursor)];
    return busy + head.len;
}

fn lookup(config: Config, cursor: usize) anyerror!usize {
    if (config.name.len == 0) return error.EmptyName;
    return survey(config, cursor);
}

pub fn run(config: Config) Slot {
    // A function declared in a struct that a function body declares: the only way a function
    // ends up inside another one, since Zig has no nested function declarations. It is what
    // gives a function fact a parent.
    const Inner = struct {
        fn busyCount(slots: []Slot) usize {
            var count: usize = 0;
            for (slots) |slot| {
                if (slot == .busy) count += 1;
            }
            return count;
        }
    };

    const fallback: Config = .{ .name = config.name, .slots = config.slots };
    const choice: Slot = if (Inner.busyCount(fallback.slots) == 0) .free else .busy;
    switch (choice) {
        .free => {
            const scratch = [_]u8{ 'a', 'b' };
            _ = scratch[1 + 1];
            switch (choice) {
                .free => return .free,
                .busy => return .busy,
            }
        },
        inline .busy => return .busy,
    }
    return switch (lookup(config, 2)) {
        .@"try" => |value| if (value == 0) .free else .busy,
        else => choice,
    };
}
