//! Problems popover state & actions: lists active-file LSP diagnostics,
//! supports keyboard/mouse navigation, and jumps straight to any diagnostic's
//! exact line and column in the code editor.

const std = @import("std");
const builtin = @import("builtin");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const protocol = @import("../lsp/protocol.zig");
const theme = @import("../theme.zig");
const autocomplete = @import("autocomplete.zig");

pub const row_height: f32 = 30;
pub const row_gap: f32 = 2;
pub const max_visible_rows: u32 = 8;

pub const Problems = struct {
    open: bool = false,
    selected: u32 = 0,
    kbd: bool = false,
    list: gooey.widgets.UniformListState = gooey.widgets.UniformListState.initWithGap(0, row_height, row_gap),
    rect: autocomplete.Rect = .{},
    footer_y: f32 = 0,
};

/// Footer click / command palette: toggles the Problems popover for the active file.
pub fn toggle(s: *AppState, g: *gooey.Window) void {
    if (s.problems.open) return close(s, g);
    const diags = s.lsp.activeDiagnosticsList();
    if (diags.len == 0) return;
    autocomplete.reset(&s.autocomplete);
    s.problems.open = true;
    s.problems.selected = 0;
    s.problems.kbd = false;
    s.problems.list.setItemCount(@intCast(diags.len));
    s.problems.list.scrollToTop();
    g.requestRender();
}

pub fn close(s: *AppState, g: *gooey.Window) void {
    if (!s.problems.open) return;
    s.problems.open = false;
    s.problems.kbd = false;
    s.problems.rect = .{};
    s.tabs.focus = true;
    g.requestRender();
}

/// Keeps the list count synchronized and closes if no diagnostics remain.
pub fn sync(s: *AppState) void {
    const p = &s.problems;
    if (!p.open) return;
    const diags = s.lsp.activeDiagnosticsList();
    if (diags.len == 0 or s.picker.open or s.palette.open) {
        p.open = false;
        p.rect = .{};
        return;
    }
    const n: u32 = @intCast(diags.len);
    if (p.list.item_count != n) p.list.setItemCount(n);
    if (p.selected >= n) p.selected = n - 1;
}

/// Jumps the editor cursor to diagnostic `index` and closes the popover.
pub fn pick(s: *AppState, g: *gooey.Window, index: u32) void {
    const diags = s.lsp.activeDiagnosticsList();
    if (index >= diags.len) {
        close(s, g);
        return;
    }
    const d = &diags[index];
    if (s.editor(g)) |ce| {
        const ta = &ce.text_area;
        const text = ta.getText();
        const byte_off = protocol.positionToByteOffset(text, .{ .line = d.line, .character = d.character });
        ta.select(null, @min(byte_off, text.len));
        // Center the target line vertically in the viewport when off-screen.
        if (ta.line_height > 0 and ta.viewport_height > 0) {
            const row = ta.lineForOffset(ta.cursor_byte);
            const target_y = @as(f32, @floatFromInt(row)) * ta.line_height;
            const ideal = @max(0, target_y - ta.viewport_height * 0.35);
            const clamped = @min(ideal, ta.maxScrollY());
            ta.scroll_offset_y = clamped;
            ta.scroll_target_y = clamped;
        }
    }
    close(s, g);
}

pub fn move(s: *AppState, delta: i32) void {
    const diags = s.lsp.activeDiagnosticsList();
    if (diags.len == 0) return;
    s.problems.kbd = true;
    const n: i32 = @intCast(diags.len);
    const cur: i32 = @intCast(@min(s.problems.selected, diags.len - 1));
    s.problems.selected = @intCast(@mod(cur + delta, n));
    s.problems.list.scrollToItem(s.problems.selected, .nearest);
}

/// Part of `Window.key_capture` while the Problems popover is open.
pub fn capture(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const p = &s.problems;
    if (!p.open) return false;

    switch (event) {
        .mouse_moved => {
            if (p.kbd) {
                p.kbd = false;
                g.requestRender();
            }
            return false;
        },
        .mouse_down => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            // Let clicks on the footer toggle button pass through cleanly without close+reopen.
            const in_footer = p.footer_y > 0 and py >= p.footer_y;
            if (!p.rect.contains(px, py) and !in_footer) {
                p.open = false;
                p.rect = .{};
                g.requestRender();
            }
            return false;
        },
        .scroll => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!p.rect.contains(px, py)) return false;
            const dir: f32 = if (builtin.os.tag == .macos) -1.0 else 1.0;
            p.list.scrollBy(@as(f32, @floatCast(ev.delta.y)) * dir);
            g.requestRender();
            return true;
        },
        .key_down => |k| {
            const ctrl = k.modifiers.ctrl;
            switch (k.key) {
                .down => move(s, 1),
                .up => move(s, -1),
                .n => if (ctrl) move(s, 1) else return false,
                .p => if (ctrl) move(s, -1) else return false,
                .@"return", .keypad_enter => pick(s, g, p.selected),
                .escape => close(s, g),
                else => return false,
            }
            g.requestRender();
            return true;
        },
        else => return false,
    }
}

test "problems toggle and move wrap around cleanly" {
    var s = AppState{};
    s.lsp.syncActiveFile("Main.java", "/tmp/Main.java");
    var d1 = protocol.Diagnostic{ .line = 2, .character = 4, .severity = .err };
    d1.setMessage("cannot find symbol");
    var d2 = protocol.Diagnostic{ .line = 8, .character = 1, .severity = .warning };
    d2.setMessage("unused import");
    s.lsp.setFileDiagnostics("/tmp/Main.java", .{ .errors = 1, .warnings = 1 }, &.{ d1, d2 });

    s.problems.open = true;
    s.problems.selected = 0;
    s.problems.kbd = false;
    move(&s, 1);
    try std.testing.expectEqual(@as(u32, 1), s.problems.selected);
    move(&s, 1);
    try std.testing.expectEqual(@as(u32, 0), s.problems.selected);
    move(&s, -1);
    try std.testing.expectEqual(@as(u32, 1), s.problems.selected);
}
