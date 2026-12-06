const std = @import("std");
const util = @import("util.zig");

const waypoints = "roygbv";

pub fn main(init: std.process.Init) !void {
    const print = std.debug.print;
    const io = init.io;

    const contents = try util.readFile(io, init.gpa, "input", 10 * 1024 * 1024);
    defer init.gpa.free(contents);

    print("Part 1: {d}\n", .{try part1(contents)});
    print("Part 2: {d}\n", .{try part2(contents)});
}

/// Follow the instructions as written, summing forward distances.
pub fn part1(contents: []const u8) !usize {
    var total_distance: usize = 0;
    var current: u8 = waypoints[0]; // robot starts on red

    for (contents) |ch| {
        if (std.ascii.isWhitespace(ch)) continue;
        total_distance += try distance(current, ch, waypoints);
        current = ch;
    }
    return total_distance;
}

/// Rearrange greedily: each move uses the remaining instruction that gives
/// the largest forward distance from the current color.
pub fn part2(contents: []const u8) !usize {
    var counts: [waypoints.len]usize = @splat(0);
    var remaining: usize = 0;

    for (contents) |ch| {
        if (std.ascii.isWhitespace(ch)) continue;
        const idx = std.mem.findScalar(u8, waypoints, ch) orelse
            return error.InvalidInstruction;
        counts[idx] += 1;
        remaining += 1;
    }

    var current: usize = 0; // red
    var total: usize = 0;

    while (remaining > 0) {
        // Distance 6 is the current color, 5 is the one behind it, ... 1 ahead.
        var d: usize = waypoints.len;
        while (d >= 1) : (d -= 1) {
            const target = (current + d) % waypoints.len;
            if (counts[target] > 0) {
                counts[target] -= 1;
                total += d;
                current = target;
                remaining -= 1;
                break;
            }
        }
    }
    return total;
}

// So if you are current at 'x' and it wants you to go 'x' you must traverse waypts.len
pub fn distance(src: u8, dst: u8, waypts: []const u8) !usize {
    if (src == dst) {
        return waypts.len;
    }
    const src_idx = std.mem.findScalar(u8, waypts, src) orelse
        return error.InvalidWaypoint;
    const dst_idx = std.mem.findScalar(u8, waypts, dst) orelse
        return error.InvalidWaypoint;

    if (src_idx > dst_idx) {
        // Wrap around the end of the cycle: go to the end, then to dst.
        return (waypts.len - src_idx) + dst_idx;
    }
    return dst_idx - src_idx;
}

test "part 1 examples" {
    try std.testing.expectEqual(@as(usize, 16), try part1("obbvb"));
    try std.testing.expectEqual(@as(usize, 11), try part1("roygbv"));
    try std.testing.expectEqual(@as(usize, 30), try part1("vbgyor"));
    try std.testing.expectEqual(@as(usize, 35), try part1("vvvvvv"));
}

test "part 2 examples" {
    try std.testing.expectEqual(@as(usize, 32), try part2("rybryb"));
    try std.testing.expectEqual(@as(usize, 33), try part2("vrvbvg"));
    try std.testing.expectEqual(@as(usize, 55), try part2("groovyyoyo"));
    try std.testing.expectEqual(@as(usize, 103), try part2("roygbvroygbvroygbv"));
}
