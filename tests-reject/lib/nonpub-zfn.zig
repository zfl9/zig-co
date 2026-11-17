// Imported by rej-zfor-not-pub.zig: `next` exists but is not `pub`.
// The non-optional return would also fail zfor's signature check if that ran first;
// the privacy diagnostic must win. The engine only runs top-level `*.zig`, so helper
// modules live in a subdirectory.
pub const It = struct {
    zfn next(self: *@This()) u32 {
        _ = self;
        _ = @yield();
        return 0;
    }
};
