const std = @import("std");

/// Reads the whole file into newly allocated memory.
///
/// Caller owns the returned slice and must free it with `allocator`.
/// `max_bytes` is a safety cap: if the file is that large or larger,
/// `error.StreamTooLong` is returned instead of allocating.
pub fn readFile(
    io: std.Io,
    allocator: std.mem.Allocator,
    sub_path: []const u8,
    max_bytes: usize,
) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, sub_path, allocator, .limited(max_bytes));
}

/// Reads the file line-by-line into the stack.
pub const LineIterator = struct {
    io: std.Io,
    file: std.Io.File,
    reader: std.Io.File.Reader,

    pub fn init(io: std.Io, sub_path: []const u8, read_buf: []u8) !LineIterator {
        const file = try std.Io.Dir.cwd().openFile(io, sub_path, .{});
        errdefer file.close(io);

        return .{
            .io = io,
            .file = file,
            .reader = file.reader(io, read_buf),
        };
    }

    pub fn deinit(self: *LineIterator) void {
        self.file.close(self.io);
    }

    pub fn next(self: *LineIterator) !?[]const u8 {
        // takeDelimiter consumes the '\n' and returns null at end-of-stream.
        // (takeDelimiterExclusive leaves the delimiter in the reader.)
        const raw_line = try self.reader.interface.takeDelimiter('\n') orelse return null;
        return std.mem.trim(u8, raw_line, "\r");
    }
};

pub fn countsMap(
    comptime T: type,
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
) !std.AutoHashMap(T, usize) {
    var counts = std.AutoHashMap(T, usize).init(allocator);
    errdefer counts.deinit();

    var read_buf: [4096]u8 = undefined;
    var lines = try LineIterator.init(io, path, &read_buf);
    defer lines.deinit();

    while (try lines.next()) |line| {
        if (line.len == 0) continue;
        const num = try std.fmt.parseInt(T, line, 10);
        const entry = try counts.getOrPut(num);
        if (!entry.found_existing) {
            entry.value_ptr.* = 0;
        }
        entry.value_ptr.* += 1;
    }
    return counts;
}

pub const Entry = struct {
    key: u64,
    count: usize,

    /// Most frequent first; ties broken by smaller key.
    pub fn lessThan(_: void, a: Entry, b: Entry) bool {
        if (a.count != b.count) return a.count > b.count;
        return a.key < b.key;
    }
};

/// Collects numeric line frequencies and sorts them by descending frequency.
/// Caller owns the returned slice and frees it with `allocator`.
pub fn sortedCounts(
    io: std.Io,
    allocator: std.mem.Allocator,
    path: []const u8,
) ![]Entry {
    var counts = try countsMap(u64, io, allocator, path);
    defer counts.deinit();

    var entries: std.ArrayList(Entry) = .empty;
    errdefer entries.deinit(allocator);

    var it = counts.iterator();
    while (it.next()) |e| {
        try entries.append(allocator, .{
            .key = e.key_ptr.*,
            .count = e.value_ptr.*,
        });
    }

    std.mem.sort(Entry, entries.items, {}, Entry.lessThan);
    return entries.toOwnedSlice(allocator);
}

// ===========================================================================
//  STATIC TOP-K / BOTTOM-K  --  READ THIS BEFORE USING
// ===========================================================================
//
//  `extremeCountsStatic`, plus the `topCountsStatic` / `bottomCountsStatic`
//  wrappers, answer "which k values occur most/least often?" with ZERO heap
//  allocations. That is the entire point -- and the entire limitation.
//
//  It works by keeping a DENSE count table indexed directly by the parsed
//  value, and that table lives on the STACK:
//
//      var counts: [max_value + 1]usize = @splat(0);
//
//  ---------------------------------------------------------------------------
//  1. max_value MUST be comptime and MUST be small
//  ---------------------------------------------------------------------------
//
//  A usize is 8 bytes on x86_64/aarch64, so the count table costs
//  8 * (max_value + 1) bytes of stack:
//
//      max_value      count slots      stack for counts
//      ---------      -----------      ----------------
//             999          1_000       ~8 KB
//           9_999         10_000       ~78 KB
//          99_999        100_000       ~780 KB
//         999_999      1_000_000       ~7.6 MB   <-- the whole default stack
//
//  There is no runtime bounds check on the table size. A frame that is too
//  large hits the guard page and crashes (SIGSEGV / stack probe failure);
//  you cannot `catch` this. Zig will happily compile it.
//
//  ---------------------------------------------------------------------------
//  2. How much stack do we actually have?
//  ---------------------------------------------------------------------------
//
//  macOS: `ulimit -s` is typically 8192 KiB = 8 MiB for the MAIN thread.
//  Zig's std.Thread default is 16 MiB, but threads created by other code
//  (raw pthreads, language runtimes, some frameworks) often default to
//  512 KiB. This function does not know what thread it is running on.
//
//  Budget, on top of the count table:
//      - 4 KiB line-reading buffer in LineIterator
//      - k * 16 bytes for the [k]TopEntry result
//      - whatever your callers already have on the stack
//
//  Practical guidance:
//      max_value <=    10_000   safe anywhere, including 512 KiB threads
//      max_value <=   100_000   OK on the main thread, verify with ulimit
//      max_value <= 1_000_000   do not do this; use an allocator
//
//  Rule of thumb: keep the table under ~64 KiB (~8k values) for portable,
//  worry-free use; under ~780 KiB (100k values) only on the main thread.
//
//  ---------------------------------------------------------------------------
//  3. Other limitations
//  ---------------------------------------------------------------------------
//
//  - The value domain must be dense and start at 0. A single huge outlier
//    (e.g. reading a u64 ID once) forces a giant table even if only a few
//    values were seen. Negative values are rejected by parseInt; values
//    greater than max_value return error.ValueOutOfRange.
//  - Digits only: parsing is `std.fmt.parseInt(usize, line, 10)`.
//  - Exactness requires counting every line, so the file is scanned in full.
//    There is no single-pass streaming top-k: you cannot know a value is
//    truly in the top k until all counts are known.
//  - Time and zeroing cost are O(max_value + lines); the table is
//    re-zeroed on every call even if the input is tiny.
//  - Every call re-opens and re-reads the file. Calling top and bottom
//    separately reads the input twice (fine for an 8 KB AoC input, wasteful
//    for large ones).
//  - k must be comptime and > 0. If fewer than k distinct values occur, the
//    remaining slots are .{ .key = 0, .count = 0 }; callers must skip them.
//  - Ties are broken by smaller key, for both .most and .least.
//
//  ---------------------------------------------------------------------------
//  4. When is it time to reach for an allocator?
//  ---------------------------------------------------------------------------
//
//  Switch to heap allocation when ANY of these is true:
//
//  - max_value is not known until runtime. Allocate a dense table on the heap
//    instead (`allocator.alloc(usize, max + 1)`) to keep the same O(max)
//    algorithm without risking the stack.
//  - The domain is sparse or large (u64 hashes, IDs, strings): use
//    `std.AutoHashMap`, whose memory is O(distinct values), not O(max_value).
//    This is what `countsMap` / `sortedCounts` already do.
//  - You need more than a handful of k, or need the full sorted list:
//    `sortedCounts` returns every entry, sorted, for one allocation.
//  - The code may run on unknown/small thread stacks, in a deep call chain,
//    or concurrently in many threads.
//  - You need to compare by something other than integer value (strings,
//    structs, custom ordering) -- the dense-index trick no longer applies.
//
//  Stay static when the domain is small, dense, non-negative, and known at
//  compile time -- which is exactly the AoC case (values 0..999).
//
//  Cheat sheet:
//      small dense domain, exact top/bottom k   -> these static functions
//      large/sparse/runtime domain, exact       -> AutoHashMap (+ allocator)
//      need full sorted output                  -> sortedCounts (+ allocator)
//      approximate top-k, O(k) memory           -> Misra-Gries style sketch
//
// ===========================================================================
pub const TopEntry = struct {
    key: usize,
    count: usize,
};

pub const Order = enum { most, least };

/// Exact top-`k` (or bottom-`k`) frequencies using only the stack: no
/// allocator anywhere. `counts` is a dense `[max_value + 1]usize` table, so
/// `max_value` should be small (e.g. 999). Returns zero-filled slots if fewer
/// than `k` values occur. `error.ValueOutOfRange` if a line holds a value
/// greater than `max_value`.
pub fn extremeCountsStatic(
    comptime max_value: usize,
    comptime k: usize,
    comptime order: Order,
    io: std.Io,
    path: []const u8,
) ![k]TopEntry {
    comptime std.debug.assert(k > 0);

    var counts: [max_value + 1]usize = @splat(0);

    var read_buf: [4096]u8 = undefined;
    var lines = try LineIterator.init(io, path, &read_buf);
    defer lines.deinit();

    while (try lines.next()) |line| {
        if (line.len == 0) continue;
        const value = try std.fmt.parseInt(usize, line, 10);
        if (value > max_value) return error.ValueOutOfRange;
        counts[value] += 1;
    }

    var result: [k]TopEntry = @splat(.{ .key = 0, .count = 0 });
    var len: usize = 0;

    for (counts, 0..) |count, value| {
        if (count == 0) continue;

        var i: usize = 0;
        while (i < len) : (i += 1) {
            const comes_before = switch (order) {
                .most => result[i].count > count or
                    (result[i].count == count and result[i].key < value),
                .least => result[i].count < count or
                    (result[i].count == count and result[i].key < value),
            };
            if (!comes_before) break;
        }
        if (i == k) continue;

        const new_len = @min(len + 1, k);
        var j: usize = new_len - 1;
        while (j > i) : (j -= 1) result[j] = result[j - 1];
        result[i] = .{ .key = value, .count = count };
        len = new_len;
    }
    return result;
}

/// Most frequent `k` values.
pub fn topCountsStatic(
    comptime max_value: usize,
    comptime k: usize,
    io: std.Io,
    path: []const u8,
) ![k]TopEntry {
    return extremeCountsStatic(max_value, k, .most, io, path);
}

/// Least frequent `k` values (ties broken by smaller key).
pub fn bottomCountsStatic(
    comptime max_value: usize,
    comptime k: usize,
    io: std.Io,
    path: []const u8,
) ![k]TopEntry {
    return extremeCountsStatic(max_value, k, .least, io, path);
}
