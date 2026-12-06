const std = @import("std");
const util = @import("utils.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const print = std.debug.print;
    const input_path = "input";

    // Stack-only top 3 (values must fit in 0..999 for this input).
    const top = try util.topCountsStatic(999, 3, io, input_path);
    var part1_answer: usize = 1;
    print("Top k frequencies:\n", .{});
    for (top, 1..) |entry, rank| {
        if (entry.count == 0) continue;
        print("{d}. {d} (x{d})\n", .{ rank, entry.key, entry.count });
        part1_answer *= entry.key;
    }
    print("\n", .{});
    print("Part1 Answer: {d}\n", .{part1_answer});

    // Same stack-only approach, least frequent first.
    const bottom = try util.bottomCountsStatic(999, 3, io, input_path);
    var part2_answer: usize = 1;
    print("\nBottom k frequencies:\n", .{});
    for (bottom, 1..) |entry, rank| {
        if (entry.count == 0) continue;
        print("{d}. {d} (x{d})\n", .{ rank, entry.key, entry.count });
        part2_answer *= entry.key;
    }
    print("Part2 Answer: {d}\n", .{part2_answer});

    // Full frequency table, sorted by descending count.
    // const allocator = init.gpa;
    // const entries = try util.sortedCounts(io, allocator, input_path);
    // defer allocator.free(entries);
    // for (entries) |entry| {
    //     print("{d}: {d}\n", .{ entry.key, entry.count });
    // }
}
