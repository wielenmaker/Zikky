//! Open files, one tab each. Every tab has its own editor (text, cursor,
//! scroll, undo), kept while the tab is hidden; closing the tab frees it.

const std = @import("std");
const gooey = @import("gooey");
const file_text = @import("file_text.zig");
const terminal = @import("../terminal/terminal.zig");

const CodeEditorState = gooey.widgets.CodeEditorState;

pub const max = 16;

/// Editor widget ids, one per slot; a tab keeps its slot while it is open.
const ids = blk: {
    var a: [max][]const u8 = undefined;
    for (&a, 0..) |*id, i| id.* = std.fmt.comptimePrint("editor{d}", .{i});
    break :blk a;
};

/// The node of a tab that has no file yet.
pub const untitled: u32 = std.math.maxInt(u32);
pub const untitled_placeholder = "Type something...";

/// Labels for untitled tabs: "Untitled", "Untitled 2", ..., "Untitled 16".
const untitled_names = blk: {
    var a: [max][]const u8 = undefined;
    a[0] = "Untitled";
    for (1..max) |i| a[i] = std.fmt.comptimePrint("Untitled {d}", .{i + 1});
    break :blk a;
};

pub const View = struct { cursor: usize = 0, scroll_y: f32 = 0 };

pub const Tab = struct {
    node: u32,
    slot: u8,
    /// 0-based index into `untitled_names` while `node == untitled`.
    untitled_index: u8 = 0,
    /// The file's bytes, owned by `std.heap.page_allocator`.
    file: []const u8 = "",
    /// Editor text; the editor rebinds it to its own buffer as you type.
    source: []const u8 = "",
    placeholder: []const u8 = "",
    /// The cursor and scroll the editor starts at, once it exists (it takes
    /// the text then too; it is created while drawing).
    pending: ?View = .{},
    /// Its terminal (⌘J), which outlives the files shown in the tab.
    term: terminal.Slot = .{},

    pub fn id(self: *const Tab) []const u8 {
        return ids[self.slot];
    }

    pub fn untitledName(self: *const Tab) []const u8 {
        return untitled_names[self.untitled_index];
    }
};

pub const Tabs = struct {
    list: [max]Tab = undefined,
    count: u8 = 0,
    current: u8 = 0,
    /// Focus the shown editor once it is drawn (after a switch or an open).
    focus: bool = false,

    pub fn items(self: *Tabs) []Tab {
        return self.list[0..self.count];
    }

    pub fn active(self: *Tabs) ?*Tab {
        return if (self.count == 0) null else &self.list[self.current];
    }

    pub fn find(self: *Tabs, node: u32) ?u8 {
        for (self.items(), 0..) |t, i| if (t.node == node) return @intCast(i);
        return null;
    }

    pub fn prevIndex(self: *const Tabs) ?u8 {
        if (self.count <= 1) return null;
        return if (self.current == 0) self.count - 1 else self.current - 1;
    }

    pub fn nextIndex(self: *const Tabs) ?u8 {
        if (self.count <= 1) return null;
        return if (self.current + 1 >= self.count) 0 else self.current + 1;
    }

    /// Smallest unused `untitled_index` among open untitled tabs.
    pub fn nextUntitledIndex(self: *const Tabs) u8 {
        var used: [max]bool = @splat(false);
        for (self.list[0..self.count]) |t| if (t.node == untitled) {
            used[t.untitled_index] = true;
        };
        return @intCast(std.mem.indexOfScalar(bool, &used, false) orelse 0);
    }

    /// Inserts a new tab after the current one; null when full. Does not load file bytes.
    pub fn insert(self: *Tabs, node: u32) ?u8 {
        if (self.count == max) return null;
        var used: [max]bool = @splat(false);
        for (self.items()) |t| used[t.slot] = true;
        const slot: u8 = @intCast(std.mem.indexOfScalar(bool, &used, false).?);
        const untitled_index: u8 = if (node == untitled) self.nextUntitledIndex() else 0;
        const at: u8 = if (self.count == 0) 0 else self.current + 1;
        std.mem.copyBackwards(Tab, self.list[at + 1 .. self.count + 1], self.list[at..self.count]);
        self.count += 1;
        self.list[at] = .{
            .node = node,
            .slot = slot,
            .untitled_index = untitled_index,
            .placeholder = if (node == untitled) untitled_placeholder else "",
        };
        return at;
    }

    /// Opens `node` in a new tab after the current one; null when full.
    pub fn add(self: *Tabs, g: *gooey.Window, node: u32, path: []const u8) ?u8 {
        const at = self.insert(node) orelse return null;
        if (node != untitled) load(&self.list[at], g, node, path);
        return at;
    }

    /// Text typed with no tab open becomes an Untitled tab, so opening a file doesn't hide it.
    pub fn adopt(self: *Tabs, g: *gooey.Window) void {
        const ce = editor(g, empty_id) orelse return;
        const text = ce.getText();
        if (self.count > 0 or text.len == 0) return;
        const copy = std.heap.page_allocator.dupe(u8, text) catch return;
        const at = self.add(g, untitled, "") orelse return;
        self.list[at].source = copy;
        self.list[at].pending = .{ .cursor = ce.text_area.cursor_byte, .scroll_y = ce.text_area.scroll_offset_y };
        self.current = at;
        drop(g, empty_id);
        scratch = "";
    }

    pub fn remove(self: *Tabs, g: *gooey.Window, i: u8) void {
        free(&self.list[i], g);
        terminal.end(&self.list[i].term);
        self.removeSlot(i);
    }

    fn removeSlot(self: *Tabs, i: u8) void {
        std.mem.copyForwards(Tab, self.list[i .. self.count - 1], self.list[i + 1 .. self.count]);
        self.count -= 1;
        if (i < self.current or self.current == self.count) self.current -|= 1;
    }

    /// Hides the current editor; the shown one takes the focus.
    pub fn leave(self: *Tabs, g: *gooey.Window) void {
        g.blurAll();
        self.focus = true;
    }
};

/// The editor shown when no file is open.
pub const empty_id = "editor";
/// Its text, which stays while files are open.
pub var scratch: []const u8 = "";

pub fn editor(g: *gooey.Window, id: []const u8) ?*CodeEditorState {
    return g.widgetState(CodeEditorState, id);
}

/// Shows `node` in `tab`; the old editor is dropped, so the file starts at the
/// top with its own undo history.
pub fn load(tab: *Tab, g: *gooey.Window, node: u32, path: []const u8) void {
    free(tab, g);
    const t = file_text.read(g.io, path);
    tab.* = .{ .node = node, .slot = tab.slot, .file = t.bytes, .source = t.bytes, .placeholder = t.message, .term = tab.term };
}

fn free(tab: *Tab, g: *gooey.Window) void {
    if (tab.file.len > 0) std.heap.page_allocator.free(tab.file);
    tab.file = "";
    drop(g, tab.id());
}

fn drop(g: *gooey.Window, id: []const u8) void {
    // The focus manager keeps a pointer to the focused editor.
    if (editor(g, id)) |ce| if (ce.isFocused()) g.blurAll();
    _ = g.element_states.remove(CodeEditorState, gooey.layout.LayoutId.fromString(id).id);
}

test "untitled tabs get distinct labels, placeholder, and insert after current" {
    var list = Tabs{};

    const t0 = list.insert(untitled).?;
    list.current = t0;
    try std.testing.expectEqual(@as(u8, 0), t0);
    try std.testing.expectEqual(untitled, list.list[t0].node);
    try std.testing.expectEqualStrings("Untitled", list.list[t0].untitledName());
    try std.testing.expectEqualStrings(untitled_placeholder, list.list[t0].placeholder);

    const t1 = list.insert(untitled).?;
    list.current = t1;
    try std.testing.expectEqual(@as(u8, 1), t1);
    try std.testing.expectEqualStrings("Untitled 2", list.list[t1].untitledName());

    // Opening after tab 0 inserts between tab 0 and tab 1.
    list.current = 0;
    const t2 = list.insert(untitled).?;
    list.current = t2;
    try std.testing.expectEqual(@as(u8, 1), t2);
    try std.testing.expectEqualStrings("Untitled", list.list[0].untitledName());
    try std.testing.expectEqualStrings("Untitled 3", list.list[1].untitledName());
    try std.testing.expectEqualStrings("Untitled 2", list.list[2].untitledName());

    // Closing "Untitled 3" keeps the remaining labels stable and reuses the gap.
    list.removeSlot(1);
    try std.testing.expectEqual(@as(u8, 2), list.count);
    try std.testing.expectEqualStrings("Untitled", list.list[0].untitledName());
    try std.testing.expectEqualStrings("Untitled 2", list.list[1].untitledName());

    const t3 = list.insert(untitled).?;
    list.current = t3;
    try std.testing.expectEqualStrings("Untitled 3", list.list[t3].untitledName());

    // Saving "Untitled" (node becomes a real tree node) frees "Untitled" for the next new tab.
    list.list[0].node = 42;
    const t4 = list.insert(untitled).?;
    try std.testing.expectEqualStrings("Untitled", list.list[t4].untitledName());
}

test "insert stops cleanly at max tabs" {
    var list = Tabs{};
    for (0..max) |i| {
        const at = list.insert(untitled).?;
        list.current = at;
        try std.testing.expectEqual(@as(u8, @intCast(i)), at);
    }
    try std.testing.expectEqualStrings("Untitled 16", list.list[max - 1].untitledName());
    try std.testing.expect(list.insert(untitled) == null);
    try std.testing.expectEqual(@as(u8, max), list.count);
}

test "prevIndex and nextIndex wrap across open tabs" {
    var list = Tabs{};
    try std.testing.expectEqual(@as(?u8, null), list.prevIndex());
    try std.testing.expectEqual(@as(?u8, null), list.nextIndex());

    _ = list.insert(untitled).?;
    list.current = 0;
    try std.testing.expectEqual(@as(?u8, null), list.prevIndex());
    try std.testing.expectEqual(@as(?u8, null), list.nextIndex());

    _ = list.insert(untitled).?;
    _ = list.insert(untitled).?;
    try std.testing.expectEqual(@as(u8, 3), list.count);

    list.current = 0;
    try std.testing.expectEqual(@as(?u8, 2), list.prevIndex());
    try std.testing.expectEqual(@as(?u8, 1), list.nextIndex());

    list.current = 1;
    try std.testing.expectEqual(@as(?u8, 0), list.prevIndex());
    try std.testing.expectEqual(@as(?u8, 2), list.nextIndex());

    list.current = 2;
    try std.testing.expectEqual(@as(?u8, 1), list.prevIndex());
    try std.testing.expectEqual(@as(?u8, 0), list.nextIndex());
}
