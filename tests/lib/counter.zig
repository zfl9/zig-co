// Imported by iterator-cross-file.zig: a pub iterator type whose `next` is also pub, so
// the loop in the importing file may call it.
pub const Counter = struct {
    end: u32,
    at: u32 = 0,

    pub fn next(self: *Counter) ?u32 {
        if (self.at == self.end) return null;
        const value = self.at;
        self.at += 1;
        return value;
    }
};
