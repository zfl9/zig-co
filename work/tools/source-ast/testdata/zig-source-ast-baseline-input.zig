//! Baseline fixture for the source index: one file that reaches every field the tool emits.
//!
//! The tool parses rather than compiles, so this file only has to parse; it is written as
//! plausible Zig anyway, because a fixture nobody can read as Zig stops being a useful example
//! of what the index accepts.
//!
//! Two things here are load-bearing for the unit a span is expressed in. The dash in this line
//! — one character, three bytes — sits before every declaration below, so a consumer that slices
//! a decoded string by a byte offset reads text one character further right and cannot notice.
//! And the `zfn` below is the only way `is_zfn` reaches `true`.

const Slot = enum {
    /// A free slot, available for reuse.
    ///
    /// The second paragraph pins the whole documentation block, not just its first line.
    free,
    busy,
};

const Bounds = struct {
    low: usize,
    high: usize,
};

const Config = struct {
    /// A member declaration: a named constant written directly in the container body, which an
    /// anchor can name (`Config.fallback_name`) but no field or function fact reaches.
    const fallback_name: []const u8 = "unnamed";

    name: []const u8,
    slots: []Slot,
    /// A field whose default is a typed literal: the rewrite drops the type this annotation
    /// already spells, which is the field shape rather than a declaration.
    bounds: Bounds = Bounds{ .low = 0, .high = 0 },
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

/// A `zfn` rather than a `fn`: upstream parses both into the same node and keeps the keyword on
/// `main_token`, so the fact has to read it there rather than infer it from the name.
/// Its `!T` return type is also load-bearing: the parser eats the `!` before parsing the type, so a
/// span read off the node alone states `T` and a comparison against `anyerror!T` reads as a
/// mismatch.
zfn drain(config: Config) !usize {
    if (config.name.len == 0) return error.EmptyName;
    return survey(config, 0);
}

/// A `while` with a continuation: the loop kind the `for` facts above do not cover, and a body
/// span that excludes both the continuation expression and the `else` block.
fn countUpTo(limit: usize) usize {
    var index: usize = 0;
    while (index < limit) : (index += 1) {
        if (index == 3) continue;
    } else {
        index = limit;
    }
    return index;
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
    // The typed spelling of the same literal, and a container field carrying one: the two shapes a
    // rewrite has to tell apart from the anonymous literal above, because their type text sits on
    // the other side of the `=`.
    const copied = Config{ .name = config.name, .slots = config.slots };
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

/// A factory's returned struct is published as a synthetic container: methods written directly in
/// it need a span owner for layout, while named children keep their own paths.
fn makeWalker(comptime read_only: bool) type {
    return struct {
        ready: bool = read_only,

        const Named = struct {
            fn inner() void {}
        };

        fn first(self: *@This()) bool {
            _ = self;
            _ = Named.inner;
            return true;
        }
        fn second(self: *@This()) void {
            _ = self.first();
        }
    };
}
