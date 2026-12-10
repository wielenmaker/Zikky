//! Auto-closing brackets and quotes in the code editor: inserts matching
//! closers (`{}`, `()`, `[]`, `""`, `''`, `` `` ``), wraps active selections,
//! skips over existing closers when typing them, and deletes empty pairs on
//! Backspace.

const std = @import("std");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const m = @import("../vim/vim_motion.zig");
const vim = @import("../vim/vim.zig");

const CodeEditorState = gooey.widgets.CodeEditorState;
const TextAreaState = gooey.widgets.TextAreaState;

/// `Window.key_capture`: handles auto-closing pairs while the code editor has focus.
pub fn capture(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const ce = s.editor(g) orelse return false;
    if (!ce.isFocused()) return false;
    if (s.settings.vim_mode and vim.vim.mode != .insert) return false;

    return switch (event) {
        .text_input => |ti| if (ti.text.len == 1) typeChar(&ce.text_area, ti.text[0]) else false,
        .key_down => |k| if (k.key == .delete and !k.modifiers.cmd and !k.modifiers.ctrl and !k.modifiers.alt)
            backspace(&ce.text_area)
        else
            false,
        else => false,
    };
}

/// Handles typing a single ASCII character in `ta`. Returns `true` if handled.
pub fn typeChar(ta: *TextAreaState, c: u8) bool {
    if (ta.hasSelection()) {
        const close = closerFor(c) orelse return false;
        return wrapSelection(ta, c, close);
    }

    if (isQuote(c)) return typeQuote(ta, c);
    if (bracketCloser(c)) |close| return typeOpenBracket(ta, c, close);
    if (bracketOpener(c)) |open| return typeCloseBracket(ta, open, c);
    return false;
}

/// Deletes both sides of an empty matching pair (`{|} → |`) on Backspace.
pub fn backspace(ta: *TextAreaState) bool {
    if (ta.preedit_buffer.items.len > 0 or ta.hasSelection()) return false;
    const t = ta.getText();
    const pos = ta.cursor_byte;
    if (pos == 0 or pos >= t.len) return false;

    const open = t[pos - 1];
    const close = closerFor(open) orelse return false;
    if (t[pos] != close) return false;
    if (isEscaped(t, pos - 1)) return false;

    // For quotes, only delete the pair if `open` actually starts a quote on this line.
    if (isQuote(open)) {
        const line_start = m.lineStart(t, pos - 1);
        if (countUnescaped(t[line_start .. pos - 1], open) % 2 == 1) return false;
    }

    ta.select(pos - 1, pos + 1);
    ta.handleKey(.{
        .key = .delete,
        .modifiers = .{},
        .characters = null,
        .characters_ignoring_modifiers = null,
        .is_repeat = false,
    }) catch {};
    return true;
}

fn wrapSelection(ta: *TextAreaState, open: u8, close: u8) bool {
    const anchor = ta.selection_anchor orelse return false;
    const cursor = ta.cursor_byte;
    const a = @min(anchor, cursor);
    const b = @max(anchor, cursor);
    const sel_len = b - a;
    const needed = sel_len + 2;

    var stack_buf: [1024]u8 = undefined;
    const heap_buf: ?[]u8 = if (needed > stack_buf.len)
        ta.allocator.alloc(u8, needed) catch return false
    else
        null;
    defer if (heap_buf) |hb| ta.allocator.free(hb);

    const out = if (heap_buf) |hb| hb else stack_buf[0..needed];
    out[0] = open;
    @memcpy(out[1 .. 1 + sel_len], ta.getText()[a..b]);
    out[1 + sel_len] = close;

    ta.insertText(out) catch return false;
    if (anchor > cursor) {
        ta.select(a + 1 + sel_len, a + 1);
    } else {
        ta.select(a + 1, a + 1 + sel_len);
    }
    return true;
}

fn typeOpenBracket(ta: *TextAreaState, open: u8, close: u8) bool {
    const t = ta.getText();
    const pos = ta.cursor_byte;
    if (isEscaped(t, pos)) return false;
    if (!shouldAutoCloseBracketBefore(t, pos)) return false;

    const pair = [2]u8{ open, close };
    ta.insertText(&pair) catch return false;
    ta.select(null, pos + 1);
    return true;
}

fn typeCloseBracket(ta: *TextAreaState, open: u8, close: u8) bool {
    const t = ta.getText();
    const pos = ta.cursor_byte;
    if (pos >= t.len or t[pos] != close or isEscaped(t, pos)) return false;

    const line = t[m.lineStart(t, pos)..m.lineEnd(t, pos)];
    if (countUnescaped(line, close) < countUnescaped(line, open)) return false;

    ta.preedit_buffer.clearRetainingCapacity();
    ta.select(null, pos + 1);
    return true;
}

fn typeQuote(ta: *TextAreaState, q: u8) bool {
    const t = ta.getText();
    const pos = ta.cursor_byte;
    if (isEscaped(t, pos)) return false;

    // Overtype an existing closing quote.
    if (pos < t.len and t[pos] == q) {
        ta.preedit_buffer.clearRetainingCapacity();
        ta.select(null, pos + 1);
        return true;
    }

    // Already inside an unclosed quote on this line: let the user close it.
    const line_start = m.lineStart(t, pos);
    if (countUnescaped(t[line_start..pos], q) % 2 == 1) return false;

    // Avoid turning `""` into `""""` (or ``` into ````), and don't close `'` in contractions like `don't`.
    if (pos > 0) {
        const prev = t[pos - 1];
        if (prev == q) return false;
        if (q == '\'' and isWord(prev)) return false;
    }

    if (pos < t.len and !isQuoteAutoCloseNext(t[pos])) return false;

    const pair = [2]u8{ q, q };
    ta.insertText(&pair) catch return false;
    ta.select(null, pos + 1);
    return true;
}

fn shouldAutoCloseBracketBefore(t: []const u8, pos: usize) bool {
    if (pos >= t.len) return true;
    const next = t[pos];
    if (isQuoteAutoCloseNext(next)) return true;
    // Allow `{` before a closing quote when inside a quoted string (e.g. `"hello {|}"`, `` `${|}` ``).
    if (isQuote(next)) {
        const line_start = m.lineStart(t, pos);
        return countUnescaped(t[line_start..pos], next) % 2 == 1;
    }
    return false;
}

fn isQuoteAutoCloseNext(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\n', '\r', '}', ')', ']', '>', ',', ';', ':', '.' => true,
        else => false,
    };
}

fn closerFor(c: u8) ?u8 {
    return switch (c) {
        '{' => '}',
        '(' => ')',
        '[' => ']',
        '"' => '"',
        '\'' => '\'',
        '`' => '`',
        else => null,
    };
}

fn bracketCloser(c: u8) ?u8 {
    return switch (c) {
        '{' => '}',
        '(' => ')',
        '[' => ']',
        else => null,
    };
}

fn bracketOpener(c: u8) ?u8 {
    return switch (c) {
        '}' => '{',
        ')' => '(',
        ']' => '[',
        else => null,
    };
}

fn isQuote(c: u8) bool {
    return c == '"' or c == '\'' or c == '`';
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isEscaped(t: []const u8, pos: usize) bool {
    var slashes: usize = 0;
    var i = pos;
    while (i > 0 and t[i - 1] == '\\') : (i -= 1) slashes += 1;
    return (slashes & 1) == 1;
}

fn countUnescaped(slice: []const u8, target: u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < slice.len) : (i += 1) {
        if (slice[i] == '\\') {
            i += 1;
            if (i >= slice.len) break;
            continue;
        }
        if (slice[i] == target) count += 1;
    }
    return count;
}

test "auto-closes brackets including nested {{}} and overtypes closers" {
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();
    const ta = &editor.text_area;

    // Single `{` at EOF
    try std.testing.expect(typeChar(ta, '{'));
    try std.testing.expectEqualStrings("{}", editor.getText());
    try std.testing.expectEqual(@as(usize, 1), editor.getCursorByte());

    // Nested `{` inside `{|}` -> `{{|}}`
    try std.testing.expect(typeChar(ta, '{'));
    try std.testing.expectEqualStrings("{{}}", editor.getText());
    try std.testing.expectEqual(@as(usize, 2), editor.getCursorByte());

    // Overtype both `}`
    try std.testing.expect(typeChar(ta, '}'));
    try std.testing.expectEqualStrings("{{}}", editor.getText());
    try std.testing.expectEqual(@as(usize, 3), editor.getCursorByte());

    try std.testing.expect(typeChar(ta, '}'));
    try std.testing.expectEqualStrings("{{}}", editor.getText());
    try std.testing.expectEqual(@as(usize, 4), editor.getCursorByte());

    // Does not auto-close before a word or opening bracket
    try editor.setText("foo");
    ta.select(null, 0);
    try std.testing.expect(!typeChar(ta, '('));

    try editor.setText("(a)");
    ta.select(null, 0);
    try std.testing.expect(!typeChar(ta, '('));

    // Inserts missing closer when line is unbalanced
    try editor.setText("((x)");
    ta.select(null, 3);
    try std.testing.expect(!typeChar(ta, ')'));

    // Auto-closes `{` inside string before closing quote, but not before opening quote
    try editor.setText("\"hello \"");
    ta.select(null, 7);
    try std.testing.expect(typeChar(ta, '{'));
    try std.testing.expectEqualStrings("\"hello {}\"", editor.getText());
    try std.testing.expectEqual(@as(usize, 8), editor.getCursorByte());

    try editor.setText("\"hello\"");
    ta.select(null, 0);
    try std.testing.expect(!typeChar(ta, '('));
}

test "auto-closes quotes, overtypes, skips escapes, contractions, and triple quotes" {
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();
    const ta = &editor.text_area;

    // Auto-close and overtype `"`
    try editor.setText("const s = ;");
    ta.select(null, 10);
    try std.testing.expect(typeChar(ta, '"'));
    try std.testing.expectEqualStrings("const s = \"\";", editor.getText());
    try std.testing.expectEqual(@as(usize, 11), editor.getCursorByte());

    try std.testing.expect(typeChar(ta, '"'));
    try std.testing.expectEqualStrings("const s = \"\";", editor.getText());
    try std.testing.expectEqual(@as(usize, 12), editor.getCursorByte());

    // Third quote does not become 4 quotes
    try editor.setText("\"\"");
    ta.select(null, 2);
    try std.testing.expect(!typeChar(ta, '"'));

    // Escaped quote inside string does not overtype or auto-close
    try editor.setText("\"a\\\"");
    ta.select(null, 3);
    try std.testing.expect(!typeChar(ta, '"'));

    // Double backslash is not escaped, so `"` overtypes
    try editor.setText("\"a\\\\\"");
    ta.select(null, 4);
    try std.testing.expect(typeChar(ta, '"'));
    try std.testing.expectEqual(@as(usize, 5), editor.getCursorByte());

    // Contraction `don't` does not auto-close `'`
    try editor.setText("don");
    ta.select(null, 3);
    try std.testing.expect(!typeChar(ta, '\''));

    // Closing an unclosed quote on the line does not auto-close
    try editor.setText("\"hello ");
    ta.select(null, 7);
    try std.testing.expect(!typeChar(ta, '"'));
}

test "wraps selection and supports single-step undo" {
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();
    const ta = &editor.text_area;

    try editor.setText("const x = foo;");
    editor.clearHistory();
    ta.select(10, 13);
    try std.testing.expect(typeChar(ta, '{'));
    try std.testing.expectEqualStrings("const x = {foo};", editor.getText());
    try std.testing.expectEqual(@as(?usize, 11), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 14), editor.getCursorByte());

    // Wrap again while still selected
    try std.testing.expect(typeChar(ta, '"'));
    try std.testing.expectEqualStrings("const x = {\"foo\"};", editor.getText());

    // Undo unwraps one layer at a time
    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("const x = {foo};", editor.getText());
    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("const x = foo;", editor.getText());
}

test "backspace deletes empty matching pair in one undoable edit" {
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();
    const ta = &editor.text_area;

    try editor.setText("fn f() {}");
    editor.clearHistory();
    ta.select(null, 8);
    try std.testing.expect(backspace(ta));
    try std.testing.expectEqualStrings("fn f() ", editor.getText());
    try std.testing.expectEqual(@as(usize, 7), editor.getCursorByte());

    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("fn f() {}", editor.getText());

    // Does not delete across an escaped opening quote
    try editor.setText("\"a\\\"\"");
    ta.select(null, 4);
    try std.testing.expect(!backspace(ta));

    // Does not delete across a closing quote followed by another quote
    try editor.setText("\"\"\"");
    ta.select(null, 2);
    try std.testing.expect(!backspace(ta));
}

test "auto-close integrates with indent Enter splitting" {
    const indent = @import("indent.zig");
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();
    const ta = &editor.text_area;

    try editor.setText("    if (ok) ");
    ta.select(null, 12);
    try std.testing.expect(typeChar(ta, '{'));
    try std.testing.expectEqualStrings("    if (ok) {}", editor.getText());
    try std.testing.expectEqual(@as(usize, 13), editor.getCursorByte());

    indent.enterIn(ta, editor.use_hard_tabs, editor.tab_size, true);
    try std.testing.expectEqualStrings("    if (ok) {\n        \n    }", editor.getText());
    try std.testing.expectEqual(@as(usize, 22), editor.getCursorByte());
}
