//! ⌘S, and asking to save before closing a tab or quitting. A tab is unsaved
//! once its editor's text differs from its file; the scratch editor (no tab
//! open) once it has any text, and saving that asks where, then opens the new
//! file in a tab.

const std = @import("std");
const gooey = @import("gooey");
const tabs = @import("tabs.zig");
const session = @import("../session.zig");
const AppState = @import("../state.zig").AppState;
const workspace = @import("../tree/workspace.zig");
const tab_actions = @import("tab_actions.zig");
const lsp_client = @import("../lsp/client.zig");
const lsp_ui = @import("../overlays/lsp_ui.zig");


const CreateMode = enum { interactive, closing };

pub const SaveAction = enum {
    /// No folder open: open the saved file's folder (keeping untitled tabs) and attach.
    open_from_empty,
    /// Saved inside the opened folder: refresh the tree and attach.
    refresh_inside,
    /// Saved outside the opened folder with no other unsaved tabs: switch to its
    /// folder (consistent with `workspace.openFile`) and open the new file.
    switch_folder,
    /// Write to disk without switching folders (closing/quitting, or another tab has unsaved edits).
    write_only,
};

const Created = union(enum) {
    none,
    attached: u32,
    switched: ?u32,
    written,
};

fn dirty(g: *gooey.Window, t: *const tabs.Tab) bool {
    const ce = tabs.editor(g, t.id()) orelse return false;
    return dirtyText(t.pending, ce.getText(), t.file);
}

pub fn dirtyText(pending: ?tabs.View, text: []const u8, file: []const u8) bool {
    return pending == null and !std.mem.eql(u8, text, file);
}

pub fn unsaved(s: *AppState, g: *gooey.Window) bool {
    if (s.tabs.active()) |t| return dirty(g, t);
    return if (s.editor(g)) |ce| ce.getText().len > 0 else false;
}

/// Unsaved tabs, and the scratch editor's text.
pub fn unsavedCount(s: *AppState, g: *gooey.Window) usize {
    var n: usize = 0;
    for (s.tabs.items()) |*t| n += @intFromBool(dirty(g, t));
    return if (s.tabs.count == 0) @intFromBool(unsaved(s, g)) else n;
}

fn hasOtherUnsaved(s: *AppState, g: *gooey.Window, except: ?*const tabs.Tab) bool {
    for (s.tabs.items()) |*t| {
        if (except) |ex| if (t == ex) continue;
        if (dirty(g, t)) return true;
    }
    return false;
}

/// Closing the window or quitting with unsaved text. Deferred: the alert runs a
/// nested event loop. Once answered, closes the window again, and the app quits.
pub fn confirmQuit(s: *AppState, g: *gooey.Window) void {
    const n = unsavedCount(s, g);
    var buf: [128]u8 = undefined;
    const message = std.fmt.bufPrintSentinel(&buf, "Do you want to save the changes to {d} file{s}?", .{ n, if (n == 1) "" else "s" }, 0) catch return;
    switch (gooey.platform.macos.alert.ask(message, "Your changes will be lost if you don't save them.", &.{ "Save", "Don't Save", "Cancel" }) orelse return) {
        0 => {
            for (s.tabs.items()) |*t| if (dirty(g, t) and !saveTab(s, g, t, .closing)) return;
            if (s.tabs.count == 0) saveScratchClosing(s, g);
            if (unsavedCount(s, g) > 0) return;
        },
        1 => {},
        else => return,
    }
    s.closing = true;
    g.platform_window.?.close();
}

/// ⌘S.
pub fn run(s: *AppState, g: *gooey.Window) void {
    const t = s.tabs.active() orelse return g.deferCommand(saveScratch);
    if (t.node == tabs.untitled) return g.deferCommand(saveUntitled);
    if (s.settings.lsp_format_on_save and lsp_ui.beginFormatOnSave(s, g, t)) return;
    _ = saveTab(s, g, t, .interactive);
}

/// Immediately writes an existing file-backed tab to disk, flushes LSP didChange/didSave,
/// and marks the tab clean. Used both directly and as the completion step of format-on-save.
pub fn writeRealTab(s: *AppState, g: *gooey.Window, t: *tabs.Tab) bool {
    if (t.node == tabs.untitled or t.node >= s.tree.node_count or t.pending != null or t.placeholder.len > 0) return false;
    const ce = tabs.editor(g, t.id()) orelse return false;
    const text = ce.getText();
    if (s.lsp_ui.format_then_save and s.lsp_ui.format_save_node == t.node) {
        s.lsp_ui.format_then_save = false;
        s.lsp_ui.format_save_node = tabs.untitled;
        s.lsp_ui.format_save_deadline_ms = 0;
    }
    std.Io.Dir.writeFile(.cwd(), g.io, .{ .sub_path = s.paths[t.node], .data = text }) catch return false;
    lsp_client.didSaveVersioned(s, s.paths[t.node], text, ce.text_area.revision);
    return markClean(t, text);
}

/// Writes the tab's text to its file, or asks where when it has none; false if nothing was saved.
fn saveTab(s: *AppState, g: *gooey.Window, t: *tabs.Tab, mode: CreateMode) bool {
    const ce = tabs.editor(g, t.id()) orelse return false;
    const text = ce.getText();
    if (t.node == tabs.untitled) {
        const view: tabs.View = .{ .cursor = ce.text_area.cursor_byte, .scroll_y = ce.text_area.scroll_offset_y };
        switch (createFile(s, g, text, mode, t)) {
            .none => return false,
            .attached => |node| attachSaved(t, node),
            .switched => |maybe_node| {
                if (maybe_node) |node| {
                    tab_actions.openNew(s, g, node);
                    if (s.tabs.active()) |opened| opened.pending = view;
                }
                return true;
            },
            .written => {},
        }
        return markClean(t, text);
    }
    return writeRealTab(s, g, t);
}

fn attachSaved(t: *tabs.Tab, node: u32) void {
    t.node = node;
    // Real tabs only use `placeholder` for unreadable/binary error messages.
    t.placeholder = "";
}

fn markClean(t: *tabs.Tab, text: []const u8) bool {
    const a = std.heap.page_allocator;
    const copy = a.dupe(u8, text) catch return false;
    if (t.file.len > 0 and t.file.ptr != t.source.ptr) a.free(t.file);
    t.file = copy;
    return true;
}

/// Whether `path` is strictly inside `dir` (never matching a sibling prefix like `/foo` vs `/foobar`).
pub fn insideDir(path: []const u8, dir: []const u8) bool {
    if (dir.len == 0 or path.len <= dir.len or !std.mem.startsWith(u8, path, dir)) return false;
    return dir[dir.len - 1] == '/' or path[dir.len] == '/';
}

/// `path` relative to `dir`, or null when `path` is outside `dir`.
pub fn relativeTo(path: []const u8, dir: []const u8) ?[]const u8 {
    if (!insideDir(path, dir)) return null;
    const rel = std.mem.trimStart(u8, path[dir.len..], "/");
    return if (rel.len > 0) rel else null;
}

pub fn planSave(no_folder: bool, inside_root: bool, mode: CreateMode, other_unsaved: bool) SaveAction {
    if (no_folder) return if (mode == .closing) .write_only else .open_from_empty;
    if (inside_root) return .refresh_inside;
    if (mode == .closing or other_unsaved) return .write_only;
    return .switch_folder;
}

/// Asks where to save `text` and writes it. Interactive saves outside the
/// opened folder open that file's folder (matching `workspace.openFile`) when
/// no other tab has unsaved edits; otherwise the file is written and the tab
/// marked clean without leaving a dirty ghost or losing other edits.
fn createFile(s: *AppState, g: *gooey.Window, text: []const u8, mode: CreateMode, except: ?*const tabs.Tab) Created {
    const has_root = !s.noFolder() and s.tree.node_count > 0;
    const dir: ?[]const u8 = if (has_root) s.paths[0] else null;
    const path = gooey.file_dialog.promptForNewPath(s.arena, .{ .directory = dir, .suggested_name = "untitled.txt", .prompt = "Save" }) orelse return .none;
    std.Io.Dir.writeFile(.cwd(), g.io, .{ .sub_path = path, .data = text }) catch return .none;
    const real = std.Io.Dir.realPathFileAlloc(.cwd(), g.io, path, s.arena) catch path;
    const rel_inside = if (has_root) relativeTo(real, s.paths[0]) else null;
    switch (planSave(!has_root, rel_inside != null, mode, hasOtherUnsaved(s, g, except))) {
        .open_from_empty => {
            const parent = std.fs.path.dirname(real) orelse return .written;
            workspace.openRoot(s, g, parent);
            if (s.tree.node_count == 0) return .written;
            const rel = relativeTo(real, s.paths[0]) orelse std.fs.path.basename(real);
            const node = session.find(s, g.io, rel) orelse return .written;
            return .{ .attached = node };
        },
        .refresh_inside => {
            workspace.refresh(s, g, "", "");
            const node = session.find(s, g.io, rel_inside.?) orelse return .written;
            return .{ .attached = node };
        },
        .switch_folder => {
            const parent = std.fs.path.dirname(real) orelse return .written;
            workspace.openRoot(s, g, parent);
            if (s.tree.node_count == 0) return .{ .switched = null };
            const rel = relativeTo(real, s.paths[0]) orelse std.fs.path.basename(real);
            return .{ .switched = session.find(s, g.io, rel) };
        },
        .write_only => return .written,
    }
}

/// A tab's × or ⌘W: closes it, asking first when it has unsaved changes.
pub fn close(s: *AppState, g: *gooey.Window, i: u8) void {
    if (!dirty(g, &s.tabs.list[i])) return tab_actions.drop(s, g, i);
    g.deferCommandWith(i, confirmClose);
}

/// Deferred: the alert runs a nested event loop.
fn confirmClose(s: *AppState, g: *gooey.Window, i: u8) void {
    if (i >= s.tabs.count) return;
    const t = &s.tabs.list[i];
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const message = std.fmt.bufPrintSentinel(&buf, "Do you want to save the changes you made to {s}?", .{s.tabName(t)}, 0) catch return;
    switch (gooey.platform.macos.alert.ask(message, "Your changes will be lost if you don't save them.", &.{ "Save", "Don't Save", "Cancel" }) orelse return) {
        0 => if (saveTab(s, g, t, .closing)) tab_actions.drop(s, g, i),
        1 => tab_actions.drop(s, g, i),
        else => {},
    }
}

/// Deferred: the save panel runs a nested event loop.
fn saveUntitled(s: *AppState, g: *gooey.Window) void {
    _ = saveTab(s, g, s.tabs.active() orelse return, .interactive);
}

/// Deferred, like `saveUntitled`: ⌘S with no tab open; the new file opens in a tab.
fn saveScratch(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (ce.getText().len == 0) return;
    const view: tabs.View = .{ .cursor = ce.text_area.cursor_byte, .scroll_y = ce.text_area.scroll_offset_y };
    const node: ?u32 = switch (createFile(s, g, ce.getText(), .interactive, null)) {
        .attached => |n| n,
        .switched => |n| n,
        .written => null,
        .none => return,
    };
    ce.clear();
    tabs.scratch = "";
    if (node) |n| {
        tab_actions.openNew(s, g, n);
        if (s.tabs.active()) |opened| opened.pending = view;
    }
}

fn saveScratchClosing(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (ce.getText().len == 0) return;
    if (createFile(s, g, ce.getText(), .closing, null) == .none) return;
    ce.clear();
    tabs.scratch = "";
}

test "insideDir and relativeTo avoid sibling prefix collisions" {
    try std.testing.expect(insideDir("/work/proj/a.zig", "/work/proj"));
    try std.testing.expectEqualStrings("a.zig", relativeTo("/work/proj/a.zig", "/work/proj").?);
    try std.testing.expectEqualStrings("sub/a.zig", relativeTo("/work/proj/sub/a.zig", "/work/proj").?);
    try std.testing.expect(!insideDir("/work/proj2/a.zig", "/work/proj"));
    try std.testing.expect(relativeTo("/work/proj2/a.zig", "/work/proj") == null);
    try std.testing.expect(!insideDir("/work/proj", "/work/proj"));
    try std.testing.expect(insideDir("/note.txt", "/"));
    try std.testing.expectEqualStrings("note.txt", relativeTo("/note.txt", "/").?);
    try std.testing.expect(!insideDir("/a.txt", ""));
}

test "dirtyText matches empty vs edited untitled close semantics" {
    // Empty untitled tab closes without prompting.
    try std.testing.expect(!dirtyText(null, "", ""));
    // Once text is typed, it prompts.
    try std.testing.expect(dirtyText(null, "hello", ""));
    // Deleting text back to empty clears dirty again.
    try std.testing.expect(!dirtyText(null, "", ""));
    // Pending initial load is never dirty.
    try std.testing.expect(!dirtyText(.{}, "hello", ""));
    // Matching saved bytes is clean.
    try std.testing.expect(!dirtyText(null, "hello", "hello"));
}

test "planSave handles inside, outside, empty workspace, and closing modes" {
    try std.testing.expectEqual(SaveAction.open_from_empty, planSave(true, false, .interactive, false));
    try std.testing.expectEqual(SaveAction.write_only, planSave(true, false, .closing, false));
    try std.testing.expectEqual(SaveAction.refresh_inside, planSave(false, true, .interactive, false));
    try std.testing.expectEqual(SaveAction.refresh_inside, planSave(false, true, .closing, true));
    try std.testing.expectEqual(SaveAction.switch_folder, planSave(false, false, .interactive, false));
    try std.testing.expectEqual(SaveAction.write_only, planSave(false, false, .interactive, true));
    try std.testing.expectEqual(SaveAction.write_only, planSave(false, false, .closing, false));
}

test "attachSaved clears untitled placeholder and markClean syncs file bytes" {
    var t = tabs.Tab{ .node = tabs.untitled, .slot = 0, .placeholder = tabs.untitled_placeholder };
    attachSaved(&t, 7);
    try std.testing.expectEqual(@as(u32, 7), t.node);
    try std.testing.expectEqualStrings("", t.placeholder);

    try std.testing.expect(markClean(&t, "saved text"));
    defer if (t.file.len > 0) std.heap.page_allocator.free(t.file);
    try std.testing.expectEqualStrings("saved text", t.file);
    try std.testing.expect(!dirtyText(null, "saved text", t.file));
}
