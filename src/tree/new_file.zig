//! The row menu's New File and New Folder: an empty `untitled` or
//! `untitled folder` in the folder, named in place like a rename. Naming a
//! file opens it; cancelling removes what was just made.

const std = @import("std");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const workspace = @import("workspace.zig");
const fs_tree = @import("fs_tree.zig");
const rename = @import("rename.zig");

pub const Kind = enum { file, folder };

pub fn run(s: *AppState, g: *gooey.Window, dir: u32, kind: Kind) void {
    const into = s.relativePath(dir);
    const name = create(s.arena, g.io, s.paths[dir], kind) orelse return;
    s.tree.expandNode(dir);
    workspace.refresh(s, g, "", "");
    const rel = if (dir == 0) name else std.fs.path.join(s.arena, &.{ into, name }) catch return;
    rename.start(s, g, fs_tree.find(s, g.io, rel) orelse return);
    rename.created = true;
}

/// Creates `untitled` / `untitled folder`, or `... 2` and so on when taken; returns its name.
fn create(arena: std.mem.Allocator, io: std.Io, dir: []const u8, kind: Kind) ?[]const u8 {
    const base = switch (kind) {
        .file => "untitled",
        .folder => "untitled folder",
    };
    for (1..100) |i| {
        const name = if (i == 1) base else std.fmt.allocPrint(arena, "{s} {d}", .{ base, i }) catch return null;
        const path = std.fs.path.join(arena, &.{ dir, name }) catch return null;
        switch (kind) {
            .file => {
                const file = std.Io.Dir.createFile(.cwd(), io, path, .{ .exclusive = true }) catch |e| switch (e) {
                    error.PathAlreadyExists => continue,
                    else => return null,
                };
                file.close(io);
            },
            .folder => {
                std.Io.Dir.createDir(.cwd(), io, path, .default_dir) catch |e| switch (e) {
                    error.PathAlreadyExists => continue,
                    else => return null,
                };
            },
        }
        return name;
    }
    return null;
}

test "create file and folder increment on collision" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const io = std.testing.io;

    const dir = try tmp.dir.realPathFileAlloc(io, ".", alloc);

    try std.testing.expectEqualStrings("untitled", create(alloc, io, dir, .file).?);
    try std.testing.expectEqualStrings("untitled 2", create(alloc, io, dir, .file).?);

    try std.testing.expectEqualStrings("untitled folder", create(alloc, io, dir, .folder).?);
    try std.testing.expectEqualStrings("untitled folder 2", create(alloc, io, dir, .folder).?);

    var d1 = try tmp.dir.openDir(io, "untitled folder", .{});
    d1.close(io);
    var d2 = try tmp.dir.openDir(io, "untitled folder 2", .{});
    d2.close(io);
}
