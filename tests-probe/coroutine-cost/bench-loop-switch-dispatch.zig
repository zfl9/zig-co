// [coroutine cost: loop-switch dispatch] The lowered loop-switch dispatch (`z`, a master switch
// over an entry-zone operand slot) against a head ordinary switch (`head`, a `while` with the same
// state machine). Modes: `z` uses `continue :sw`, `head` uses `while` + ordinary `switch`. Run:
// ./work/suites/run-coroutine-cost.sh bench-loop-switch-dispatch
// Reading: the shape rule is in docs/z-spec.md §1.1, the readings in docs/perf-baseline.md §2.15.
// This probe is a measurement instrument, not a test.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const cases: u32 = 64;
const total: u32 = cases * (cases - 1) / 2;
var sink: u32 = 0;

zfn loop_switch(seed: u32) u32 {
    var acc: u32 = seed;
    const state: u32 = 0;
    sw: switch (state) {
        0 => {
            @yield();
            acc +%= 0;
            continue :sw 1;
        },
        1 => {
            @yield();
            acc +%= 1;
            continue :sw 2;
        },
        2 => {
            @yield();
            acc +%= 2;
            continue :sw 3;
        },
        3 => {
            @yield();
            acc +%= 3;
            continue :sw 4;
        },
        4 => {
            @yield();
            acc +%= 4;
            continue :sw 5;
        },
        5 => {
            @yield();
            acc +%= 5;
            continue :sw 6;
        },
        6 => {
            @yield();
            acc +%= 6;
            continue :sw 7;
        },
        7 => {
            @yield();
            acc +%= 7;
            continue :sw 8;
        },
        8 => {
            @yield();
            acc +%= 8;
            continue :sw 9;
        },
        9 => {
            @yield();
            acc +%= 9;
            continue :sw 10;
        },
        10 => {
            @yield();
            acc +%= 10;
            continue :sw 11;
        },
        11 => {
            @yield();
            acc +%= 11;
            continue :sw 12;
        },
        12 => {
            @yield();
            acc +%= 12;
            continue :sw 13;
        },
        13 => {
            @yield();
            acc +%= 13;
            continue :sw 14;
        },
        14 => {
            @yield();
            acc +%= 14;
            continue :sw 15;
        },
        15 => {
            @yield();
            acc +%= 15;
            continue :sw 16;
        },
        16 => {
            @yield();
            acc +%= 16;
            continue :sw 17;
        },
        17 => {
            @yield();
            acc +%= 17;
            continue :sw 18;
        },
        18 => {
            @yield();
            acc +%= 18;
            continue :sw 19;
        },
        19 => {
            @yield();
            acc +%= 19;
            continue :sw 20;
        },
        20 => {
            @yield();
            acc +%= 20;
            continue :sw 21;
        },
        21 => {
            @yield();
            acc +%= 21;
            continue :sw 22;
        },
        22 => {
            @yield();
            acc +%= 22;
            continue :sw 23;
        },
        23 => {
            @yield();
            acc +%= 23;
            continue :sw 24;
        },
        24 => {
            @yield();
            acc +%= 24;
            continue :sw 25;
        },
        25 => {
            @yield();
            acc +%= 25;
            continue :sw 26;
        },
        26 => {
            @yield();
            acc +%= 26;
            continue :sw 27;
        },
        27 => {
            @yield();
            acc +%= 27;
            continue :sw 28;
        },
        28 => {
            @yield();
            acc +%= 28;
            continue :sw 29;
        },
        29 => {
            @yield();
            acc +%= 29;
            continue :sw 30;
        },
        30 => {
            @yield();
            acc +%= 30;
            continue :sw 31;
        },
        31 => {
            @yield();
            acc +%= 31;
            continue :sw 32;
        },
        32 => {
            @yield();
            acc +%= 32;
            continue :sw 33;
        },
        33 => {
            @yield();
            acc +%= 33;
            continue :sw 34;
        },
        34 => {
            @yield();
            acc +%= 34;
            continue :sw 35;
        },
        35 => {
            @yield();
            acc +%= 35;
            continue :sw 36;
        },
        36 => {
            @yield();
            acc +%= 36;
            continue :sw 37;
        },
        37 => {
            @yield();
            acc +%= 37;
            continue :sw 38;
        },
        38 => {
            @yield();
            acc +%= 38;
            continue :sw 39;
        },
        39 => {
            @yield();
            acc +%= 39;
            continue :sw 40;
        },
        40 => {
            @yield();
            acc +%= 40;
            continue :sw 41;
        },
        41 => {
            @yield();
            acc +%= 41;
            continue :sw 42;
        },
        42 => {
            @yield();
            acc +%= 42;
            continue :sw 43;
        },
        43 => {
            @yield();
            acc +%= 43;
            continue :sw 44;
        },
        44 => {
            @yield();
            acc +%= 44;
            continue :sw 45;
        },
        45 => {
            @yield();
            acc +%= 45;
            continue :sw 46;
        },
        46 => {
            @yield();
            acc +%= 46;
            continue :sw 47;
        },
        47 => {
            @yield();
            acc +%= 47;
            continue :sw 48;
        },
        48 => {
            @yield();
            acc +%= 48;
            continue :sw 49;
        },
        49 => {
            @yield();
            acc +%= 49;
            continue :sw 50;
        },
        50 => {
            @yield();
            acc +%= 50;
            continue :sw 51;
        },
        51 => {
            @yield();
            acc +%= 51;
            continue :sw 52;
        },
        52 => {
            @yield();
            acc +%= 52;
            continue :sw 53;
        },
        53 => {
            @yield();
            acc +%= 53;
            continue :sw 54;
        },
        54 => {
            @yield();
            acc +%= 54;
            continue :sw 55;
        },
        55 => {
            @yield();
            acc +%= 55;
            continue :sw 56;
        },
        56 => {
            @yield();
            acc +%= 56;
            continue :sw 57;
        },
        57 => {
            @yield();
            acc +%= 57;
            continue :sw 58;
        },
        58 => {
            @yield();
            acc +%= 58;
            continue :sw 59;
        },
        59 => {
            @yield();
            acc +%= 59;
            continue :sw 60;
        },
        60 => {
            @yield();
            acc +%= 60;
            continue :sw 61;
        },
        61 => {
            @yield();
            acc +%= 61;
            continue :sw 62;
        },
        62 => {
            @yield();
            acc +%= 62;
            continue :sw 63;
        },
        63 => {
            @yield();
            acc +%= 63;
        },
        else => unreachable,
    }
    return acc;
}

zfn head_switch(seed: u32) u32 {
    var acc: u32 = seed;
    var state: u32 = 0;
    while (true) {
        switch (state) {
            0 => {
                @yield();
                acc +%= 0;
                state = 1;
            },
            1 => {
                @yield();
                acc +%= 1;
                state = 2;
            },
            2 => {
                @yield();
                acc +%= 2;
                state = 3;
            },
            3 => {
                @yield();
                acc +%= 3;
                state = 4;
            },
            4 => {
                @yield();
                acc +%= 4;
                state = 5;
            },
            5 => {
                @yield();
                acc +%= 5;
                state = 6;
            },
            6 => {
                @yield();
                acc +%= 6;
                state = 7;
            },
            7 => {
                @yield();
                acc +%= 7;
                state = 8;
            },
            8 => {
                @yield();
                acc +%= 8;
                state = 9;
            },
            9 => {
                @yield();
                acc +%= 9;
                state = 10;
            },
            10 => {
                @yield();
                acc +%= 10;
                state = 11;
            },
            11 => {
                @yield();
                acc +%= 11;
                state = 12;
            },
            12 => {
                @yield();
                acc +%= 12;
                state = 13;
            },
            13 => {
                @yield();
                acc +%= 13;
                state = 14;
            },
            14 => {
                @yield();
                acc +%= 14;
                state = 15;
            },
            15 => {
                @yield();
                acc +%= 15;
                state = 16;
            },
            16 => {
                @yield();
                acc +%= 16;
                state = 17;
            },
            17 => {
                @yield();
                acc +%= 17;
                state = 18;
            },
            18 => {
                @yield();
                acc +%= 18;
                state = 19;
            },
            19 => {
                @yield();
                acc +%= 19;
                state = 20;
            },
            20 => {
                @yield();
                acc +%= 20;
                state = 21;
            },
            21 => {
                @yield();
                acc +%= 21;
                state = 22;
            },
            22 => {
                @yield();
                acc +%= 22;
                state = 23;
            },
            23 => {
                @yield();
                acc +%= 23;
                state = 24;
            },
            24 => {
                @yield();
                acc +%= 24;
                state = 25;
            },
            25 => {
                @yield();
                acc +%= 25;
                state = 26;
            },
            26 => {
                @yield();
                acc +%= 26;
                state = 27;
            },
            27 => {
                @yield();
                acc +%= 27;
                state = 28;
            },
            28 => {
                @yield();
                acc +%= 28;
                state = 29;
            },
            29 => {
                @yield();
                acc +%= 29;
                state = 30;
            },
            30 => {
                @yield();
                acc +%= 30;
                state = 31;
            },
            31 => {
                @yield();
                acc +%= 31;
                state = 32;
            },
            32 => {
                @yield();
                acc +%= 32;
                state = 33;
            },
            33 => {
                @yield();
                acc +%= 33;
                state = 34;
            },
            34 => {
                @yield();
                acc +%= 34;
                state = 35;
            },
            35 => {
                @yield();
                acc +%= 35;
                state = 36;
            },
            36 => {
                @yield();
                acc +%= 36;
                state = 37;
            },
            37 => {
                @yield();
                acc +%= 37;
                state = 38;
            },
            38 => {
                @yield();
                acc +%= 38;
                state = 39;
            },
            39 => {
                @yield();
                acc +%= 39;
                state = 40;
            },
            40 => {
                @yield();
                acc +%= 40;
                state = 41;
            },
            41 => {
                @yield();
                acc +%= 41;
                state = 42;
            },
            42 => {
                @yield();
                acc +%= 42;
                state = 43;
            },
            43 => {
                @yield();
                acc +%= 43;
                state = 44;
            },
            44 => {
                @yield();
                acc +%= 44;
                state = 45;
            },
            45 => {
                @yield();
                acc +%= 45;
                state = 46;
            },
            46 => {
                @yield();
                acc +%= 46;
                state = 47;
            },
            47 => {
                @yield();
                acc +%= 47;
                state = 48;
            },
            48 => {
                @yield();
                acc +%= 48;
                state = 49;
            },
            49 => {
                @yield();
                acc +%= 49;
                state = 50;
            },
            50 => {
                @yield();
                acc +%= 50;
                state = 51;
            },
            51 => {
                @yield();
                acc +%= 51;
                state = 52;
            },
            52 => {
                @yield();
                acc +%= 52;
                state = 53;
            },
            53 => {
                @yield();
                acc +%= 53;
                state = 54;
            },
            54 => {
                @yield();
                acc +%= 54;
                state = 55;
            },
            55 => {
                @yield();
                acc +%= 55;
                state = 56;
            },
            56 => {
                @yield();
                acc +%= 56;
                state = 57;
            },
            57 => {
                @yield();
                acc +%= 57;
                state = 58;
            },
            58 => {
                @yield();
                acc +%= 58;
                state = 59;
            },
            59 => {
                @yield();
                acc +%= 59;
                state = 60;
            },
            60 => {
                @yield();
                acc +%= 60;
                state = 61;
            },
            61 => {
                @yield();
                acc +%= 61;
                state = 62;
            },
            62 => {
                @yield();
                acc +%= 62;
                state = 63;
            },
            63 => {
                @yield();
                acc +%= 63;
                return acc;
            },
            else => unreachable,
        }
    }
    return acc;
}

fn run(comptime f: anytype, tasks_n: usize, mode: []const u8) !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const tasks = try alloc.alloc(*@Task(), tasks_n);
    defer alloc.free(tasks);
    for (tasks, 0..) |*slot, i| {
        slot.* = try @spawn(alloc, f, .{@as(u32, @intCast(i))});
    }
    var timer = try std.time.Timer.start();
    var resumes: usize = 0;
    for (tasks, 0..) |task, i| {
        while (task.state == .yielded) {
            @resume(task, {});
            resumes += 1;
        }
        const expected: u32 = @as(u32, @intCast(i)) +% total;
        if (task.state.done != expected) return error.BadResult;
        sink +%= task.state.done;
    }
    const ns = timer.read();
    for (tasks) |task| task.free(alloc);
    const dispatches = resumes + tasks_n;
    std.debug.print("mode={s} tasks={d} dispatches={d} ps_per_dispatch={d} ps_per_resume={d}\n", .{
        mode, tasks_n, dispatches, ns * 1000 / dispatches, ns * 1000 / resumes,
    });
}

pub fn main() !void {
    var args = std.process.args();
    _ = args.next();
    const tasks_n = try std.fmt.parseInt(usize, args.next() orelse "20000", 10);
    const mode = args.next() orelse "z";
    if (std.mem.eql(u8, mode, "z")) {
        try run(loop_switch, tasks_n, mode);
    } else if (std.mem.eql(u8, mode, "head")) {
        try run(head_switch, tasks_n, mode);
    } else {
        return error.UnknownMode;
    }
    std.mem.doNotOptimizeAway(sink);
}
