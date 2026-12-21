//! Auto-indentation on Enter in the code editor: keeps the current line's
//! leading whitespace, adds one level after `{`, `(`, `[` (or `:` at a
//! non-comment code line's end), and splits matching pairs (`{|} → {\n    |\n}`).

const std = @import("std");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const m = @import("../vim/vim_motion.zig");

const CodeEditorState = gooey.widgets.CodeEditorState;
const TextAreaState = gooey.widgets.TextAreaState;

pub const Result = struct {
    text: []const u8,
    /// Byte offset inside `text` where the cursor lands.
    cursor_offset: usize,
};

/// `Window.key_capture`: handles Enter while the code editor has focus.
pub fn capture(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const k = switch (event) {
        .key_down => |k| k,
        else => return false,
    };
    if (k.key != .@"return" and k.key != .keypad_enter) return false;
    if (k.modifiers.cmd or k.modifiers.ctrl or k.modifiers.alt) return false;
    const ce = s.editor(g) orelse return false;
    if (!ce.isFocused()) return false;
    const allow_colon = if (s.tabs.active()) |t| !isProse(s.tabName(t)) else true;
    enterIn(&ce.text_area, ce.use_hard_tabs, ce.tab_size, allow_colon);
    return true;
}

/// Inserts an auto-indented newline into `ta`, replacing any selection.
pub fn enterIn(ta: *TextAreaState, use_hard_tabs: bool, tab_size: u8, allow_colon: bool) void {
    const t = ta.getText();
    const a = if (ta.selection_anchor) |anchor| @min(anchor, ta.cursor_byte) else ta.cursor_byte;
    const b = if (ta.selection_anchor) |anchor| @max(anchor, ta.cursor_byte) else ta.cursor_byte;

    var buf: [1024]u8 = undefined;
    const out = build(&buf, t, a, b, use_hard_tabs, tab_size, allow_colon);
    ta.insertText(out.text) catch return;
    if (out.cursor_offset < out.text.len) ta.select(null, a + out.cursor_offset);
}

/// Computes the text to insert and cursor offset within it for an Enter replacing `t[a..b]`.
pub fn build(buf: []u8, t: []const u8, a: usize, b: usize, use_hard_tabs: bool, tab_size: u8, allow_colon: bool) Result {
    const line_start = m.lineStart(t, a);
    const line_end = m.lineEnd(t, b);

    // Leading whitespace on the logical line, clamped to `a` so Enter at column 0
    // or inside indentation doesn't duplicate spaces before the rest of the line.
    var indent_end = line_start;
    while (indent_end < a and isBlank(t[indent_end])) : (indent_end += 1) {}
    const base = t[line_start..indent_end];

    // Last non-blank character before `a` on the same logical line.
    var before = a;
    while (before > line_start and isBlank(t[before - 1])) : (before -= 1) {}
    const prev: u8 = if (before > line_start) t[before - 1] else 0;

    const close = closerFor(prev);
    const split = close != null and b < line_end and t[b] == close.?;
    const extra = close != null or
        (allow_colon and prev == ':' and onlyBlank(t[b..line_end]) and !isComment(t[indent_end..before]));

    var step_buf: [16]u8 = undefined;
    const step: []const u8 = if (!extra)
        ""
    else if (use_hard_tabs or (base.len > 0 and base[0] == '\t'))
        "\t"
    else blk: {
        const count = @min(tab_size, step_buf.len);
        @memset(step_buf[0..count], ' ');
        break :blk step_buf[0..count];
    };

    if (split) {
        const max_base = if (buf.len > step.len + 2) (buf.len - step.len - 2) / 2 else 0;
        const n = @min(base.len, max_base);
        var len: usize = 0;
        buf[len] = '\n';
        len += 1;
        @memcpy(buf[len .. len + n], base[0..n]);
        len += n;
        @memcpy(buf[len .. len + step.len], step);
        len += step.len;
        const cursor_offset = len;
        buf[len] = '\n';
        len += 1;
        @memcpy(buf[len .. len + n], base[0..n]);
        len += n;
        return .{ .text = buf[0..len], .cursor_offset = cursor_offset };
    }

    const max_base = if (buf.len > step.len + 1) buf.len - step.len - 1 else 0;
    const n = @min(base.len, max_base);
    var len: usize = 0;
    buf[len] = '\n';
    len += 1;
    @memcpy(buf[len .. len + n], base[0..n]);
    len += n;
    @memcpy(buf[len .. len + step.len], step);
    len += step.len;
    return .{ .text = buf[0..len], .cursor_offset = len };
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t';
}

fn onlyBlank(s: []const u8) bool {
    for (s) |c| if (c != ' ' and c != '\t' and c != '\r') return false;
    return true;
}

fn closerFor(c: u8) ?u8 {
    return switch (c) {
        '{' => '}',
        '(' => ')',
        '[' => ']',
        else => null,
    };
}

fn isComment(line: []const u8) bool {
    return std.mem.startsWith(u8, line, "//") or
        std.mem.startsWith(u8, line, "#") or
        std.mem.startsWith(u8, line, "--") or
        std.mem.startsWith(u8, line, "/*") or
        std.mem.startsWith(u8, line, "*");
}

fn isProse(name: []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse
        return std.mem.eql(u8, name, "README") or std.mem.eql(u8, name, "CHANGELOG");
    const ext = name[dot + 1 ..];
    for (&[_][]const u8{ "md", "markdown", "mdx", "mkd", "txt" }) |e| {
        if (std.ascii.eqlIgnoreCase(ext, e)) return true;
    }
    return false;
}

test "preserves leading spaces and tabs" {
    var buf: [256]u8 = undefined;
    const r1 = build(&buf, "    const x = 1;", 16, 16, false, 4, true);
    try std.testing.expectEqualStrings("\n    ", r1.text);
    try std.testing.expectEqual(@as(usize, 5), r1.cursor_offset);

    const r2 = build(&buf, "\t\tfoo()", 7, 7, false, 4, true);
    try std.testing.expectEqualStrings("\n\t\t", r2.text);
    try std.testing.expectEqual(@as(usize, 3), r2.cursor_offset);
}

test "clamps indent when cursor is inside leading whitespace" {
    var buf: [256]u8 = undefined;
    const r0 = build(&buf, "    foo()", 0, 0, false, 4, true);
    try std.testing.expectEqualStrings("\n", r0.text);

    const r2 = build(&buf, "    foo()", 2, 2, false, 4, true);
    try std.testing.expectEqualStrings("\n  ", r2.text);
}

test "adds indent level after openers and splits matching pairs" {
    var buf: [256]u8 = undefined;
    // Open brace at end of line
    const r1 = build(&buf, "    if (ok) {", 13, 13, false, 4, true);
    try std.testing.expectEqualStrings("\n        ", r1.text);
    try std.testing.expectEqual(@as(usize, 9), r1.cursor_offset);

    // Between matching braces
    const r2 = build(&buf, "    fn main() {}", 15, 15, false, 4, true);
    try std.testing.expectEqualStrings("\n        \n    ", r2.text);
    try std.testing.expectEqual(@as(usize, 9), r2.cursor_offset);

    // Tab-indented line adds a tab
    const r3 = build(&buf, "\tif (ok) {", 10, 10, false, 4, true);
    try std.testing.expectEqualStrings("\n\t\t", r3.text);

    // Colon at EOL in code vs mid-line vs comment vs prose
    const r4 = build(&buf, "  def foo():", 12, 12, false, 4, true);
    try std.testing.expectEqualStrings("\n      ", r4.text);

    const r5 = build(&buf, "  x: u32", 4, 4, false, 4, true);
    try std.testing.expectEqualStrings("\n  ", r5.text);

    const r6 = build(&buf, "  // Note:", 10, 10, false, 4, true);
    try std.testing.expectEqualStrings("\n  ", r6.text);

    const r7 = build(&buf, "  Note:", 7, 7, false, 4, false);
    try std.testing.expectEqualStrings("\n  ", r7.text);
}

test "enterIn updates CodeEditorState with undo support and soft wrap" {
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();

    // Split braces and verify cursor lands on the indented middle line, and one Undo reverts it.
    try editor.setText("    fn f() {}");
    editor.clearHistory();
    editor.text_area.select(null, 12);
    enterIn(&editor.text_area, editor.use_hard_tabs, editor.tab_size, true);
    try std.testing.expectEqualStrings("    fn f() {\n        \n    }", editor.getText());
    try std.testing.expectEqual(@as(usize, 21), editor.getCursorByte());
    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("    fn f() {}", editor.getText());
    try std.testing.expectEqual(@as(usize, 12), editor.getCursorByte());

    // Replacing a selection between parens (and one Undo restores the selection).
    try editor.setText("  call(abc)");
    editor.clearHistory();
    editor.text_area.select(7, 10);
    enterIn(&editor.text_area, editor.use_hard_tabs, editor.tab_size, true);
    try std.testing.expectEqualStrings("  call(\n      \n  )", editor.getText());
    try std.testing.expectEqual(@as(usize, 14), editor.getCursorByte());
    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("  call(abc)", editor.getText());

    // Wrapped long line still keeps its logical line's indent and hanging-indents continuations.
    editor.text_area.soft_wrap = true;
    editor.text_area.wrap_cols = 24;
    editor.text_area.wrap_cell_width = 8;
    try editor.setText("    boolean x = existing.amount();");
    try std.testing.expectEqual(@as(usize, 2), editor.text_area.lineCount());
    try std.testing.expectEqualStrings("    boolean x = ", editor.text_area.lineContent(0));
    try std.testing.expectEqualStrings("existing.amount();", editor.text_area.lineContent(1));
    try std.testing.expectEqual(@as(usize, 0), editor.text_area.rowIndentCols(0));
    try std.testing.expectEqual(@as(usize, 4), editor.text_area.rowIndentCols(1));
    try std.testing.expectEqual(@as(f32, 32), editor.text_area.rowIndentX(1));

    editor.text_area.wrap_cols = 10;
    try editor.setText("    abcdefghijklmno");
    editor.text_area.select(null, 19);
    enterIn(&editor.text_area, editor.use_hard_tabs, editor.tab_size, true);
    try std.testing.expectEqualStrings("    abcdefghijklmno\n    ", editor.getText());
    try std.testing.expectEqual(@as(usize, 24), editor.getCursorByte());
}

test "prose detection" {
    try std.testing.expect(isProse("README.md"));
    try std.testing.expect(isProse("README"));
    try std.testing.expect(isProse("notes.TXT"));
    try std.testing.expect(!isProse("main.py"));
    try std.testing.expect(!isProse("config.yaml"));
    try std.testing.expect(!isProse("Untitled"));
}
