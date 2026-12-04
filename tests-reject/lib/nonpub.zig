// Imported by rej-for-next-not-pub.zig and rej-for-inline-private-next.zig:
// `next` exists but is not `pub`.
// The engine only runs top-level `*.zig` in the corpus directory, so helper
// modules live in a subdirectory.
pub const It = struct {
    at: u32 = 0,

    fn next(self: *@This()) ?u32 {
        if (self.at == 2) return null;
        self.at += 1;
        return self.at;
    }
};
