//! LSP autocomplete controller: triggers `textDocument/completion` on trigger
//! characters, identifier typing, or Ctrl+Space; filters and ranks candidates
//! client-side as you type; handles keyboard/pointer navigation and accepts
//! completions cleanly with full undo support.

const std = @import("std");
const builtin = @import("builtin");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const features = @import("../lsp/features.zig");
const protocol = @import("../lsp/protocol.zig");
const lsp_client = @import("../lsp/client.zig");
const vim = @import("../vim/vim.zig");

const CodeEditorState = gooey.widgets.CodeEditorState;
const alloc = std.heap.smp_allocator;

pub const row_height: f32 = 28;
pub const row_gap: f32 = 2;
pub const max_visible_rows: u32 = 8;

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn contains(self: Rect, px: f32, py: f32) bool {
        return self.w > 0 and self.h > 0 and
            px >= self.x and px < self.x + self.w and
            py >= self.y and py < self.y + self.h;
    }
};

const Match = struct {
    index: u16,
    score: i32,
};

pub const Autocomplete = struct {
    open: bool = false,
    count: u32 = 0,
    selected: u32 = 0,
    list: gooey.widgets.UniformListState = gooey.widgets.UniformListState.initWithGap(0, row_height, row_gap),

    /// Byte offset where the typed prefix starts, and the start of its logical line.
    prefix_start: usize = 0,
    line_start: usize = 0,

    /// In-flight LSP completion request tracking.
    pending_request_id: ?u64 = null,
    requested_editor: usize = 0,
    requested_revision: u64 = 0,

    /// Last observed editor state for detecting edits and cursor movement.
    seen_editor: usize = 0,
    seen_revision: u64 = 0,
    seen_cursor: usize = 0,
    seen_initialized: bool = false,

    /// Suppresses immediate auto-retrigger on the exact revision created by
    /// accepting a completion or pressing Esc.
    dismissed_revision: ?u64 = null,

    /// On-screen hit regions written by `AutocompleteView` each frame.
    menu_rect: Rect = .{},
    doc_rect: Rect = .{},
    has_doc: bool = false,
};

// Static backing buffers keep `AppState` small for stack-allocated unit tests.
var raw: features.CompletionList = .{};
var matches: [features.max_completion_items]Match = undefined;
var prefix_buf: [128]u8 = undefined;
var prefix_len: usize = 0;

pub fn prefix() []const u8 {
    return prefix_buf[0..prefix_len];
}

pub fn itemAt(i: u32) *const features.CompletionItem {
    return &raw.items[matches[i].index];
}

pub fn selectedItem(ac: *const Autocomplete) ?*const features.CompletionItem {
    if (!ac.open or ac.count == 0 or ac.selected >= ac.count) return null;
    return itemAt(ac.selected);
}

/// Command palette / Ctrl+Space: manually triggers LSP completion at the cursor.
pub fn triggerCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (s.lsp.status != .ready or !s.lsp.capabilities.completion) return;
    if (s.settings.vim_mode and vim.vim.mode != .insert) return;
    s.autocomplete.dismissed_revision = null;
    requestAtCursor(s, ce, .invoked, null);
    g.requestRender();
}

/// Closes the autocomplete popover and cancels any in-flight completion request.
pub fn close(s: *AppState, g: *gooey.Window) void {
    reset(&s.autocomplete);
    lsp_client.cancelCompletion();
    g.requestRender();
}

pub fn reset(ac: *Autocomplete) void {
    ac.open = false;
    ac.count = 0;
    ac.selected = 0;
    ac.pending_request_id = null;
    ac.menu_rect = .{};
    ac.doc_rect = .{};
    ac.has_doc = false;
    ac.list.setItemCount(0);
}

/// Called each frame after `lsp_client.sync`: delivers completed LSP responses,
/// filters as the user types, auto-triggers on trigger characters or identifiers,
/// and dismisses when focus, tab, mode, or line changes.
pub fn sync(s: *AppState, g: *gooey.Window) void {
    const ac = &s.autocomplete;

    // 1. Always drain any completion payload arrived from `lsp_client.sync`.
    const arrived = lsp_client.takeCompletionResponse();
    defer if (arrived) |*p| {
        var copy = p.*;
        copy.deinit();
    };

    if (s.picker.open or s.palette.open or s.find.open or s.lsp.status != .ready) {
        if (ac.open or ac.pending_request_id != null) reset(ac);
        ac.seen_initialized = false;
        return;
    }

    const ce = s.editor(g) orelse {
        if (ac.open or ac.pending_request_id != null) reset(ac);
        ac.seen_initialized = false;
        return;
    };
    const ta = &ce.text_area;
    const editor_ptr = @intFromPtr(ce);

    if (!ce.isFocused() or (s.settings.vim_mode and vim.vim.mode != .insert)) {
        if (ac.open or ac.pending_request_id != null) reset(ac);
        ac.seen_editor = editor_ptr;
        ac.seen_revision = ta.revision;
        ac.seen_cursor = ta.cursor_byte;
        ac.seen_initialized = true;
        return;
    }

    // 2. Deliver an arriving completion response if it matches our latest request.
    if (arrived) |payload| {
        if (ac.pending_request_id) |want_id| {
            if (payload.request_id == want_id) {
                ac.pending_request_id = null;
                const text = ta.getText();
                const cur = @min(ta.cursor_byte, text.len);
                const ls = lineStart(text, cur);
                if (editor_ptr == ac.requested_editor and !ta.hasSelection() and ls == ac.line_start and cur >= ac.prefix_start) {
                    const live_prefix = text[ac.prefix_start..cur];
                    features.parseCompletionFilteredInto(alloc, payload.json, live_prefix, &raw) catch {
                        raw.count = 0;
                    };
                    rebuildMatches(ac, live_prefix);
                    ac.open = ac.count > 0;
                    // If the user typed further while this request was in flight,
                    // re-query the server at the latest cursor/prefix so server-side
                    // filtering (e.g. JDTLS) returns exact matches for the full token.
                    if (ta.revision != ac.requested_revision and live_prefix.len > 0) {
                        requestAtCursor(s, ce, if (raw.is_incomplete) .incomplete else .invoked, null);
                    }
                    g.requestRender();
                }
            }
        }
    }

    // 3. Observe editor edits and cursor movement.
    if (!ac.seen_initialized or ac.seen_editor != editor_ptr) {
        if (ac.open or ac.pending_request_id != null) reset(ac);
        ac.seen_editor = editor_ptr;
        ac.seen_revision = ta.revision;
        ac.seen_cursor = ta.cursor_byte;
        ac.seen_initialized = true;
        return;
    }

    const prev_rev = ac.seen_revision;
    const prev_cursor = ac.seen_cursor;
    ac.seen_revision = ta.revision;
    ac.seen_cursor = ta.cursor_byte;

    if (ta.hasSelection()) {
        if (ac.open or ac.pending_request_id != null) reset(ac);
        return;
    }

    const rev_changed = ta.revision != prev_rev;
    const cursor_changed = ta.cursor_byte != prev_cursor;

    if (rev_changed) {
        if (ac.dismissed_revision) |dr| {
            if (dr == ta.revision) {
                ac.dismissed_revision = null;
                return;
            }
            ac.dismissed_revision = null;
        }
        handleEdit(s, g, ce, prev_cursor);
    } else if (cursor_changed and (ac.open or ac.pending_request_id != null)) {
        reset(ac);
        lsp_client.cancelCompletion();
    }
}

fn handleEdit(s: *AppState, g: *gooey.Window, ce: *CodeEditorState, prev_cursor: usize) void {
    const ac = &s.autocomplete;
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const ls = lineStart(text, cur);
    const prev_ch: ?u8 = if (cur > ls) text[cur - 1] else null;

    // A) Trigger character just typed (e.g. `.` or `:`): fire fresh request when auto-popup is enabled.
    if (s.settings.lsp_autocomplete) {
        if (prev_ch) |ch| {
            if (cur > prev_cursor and s.lsp.capabilities.isCompletionTrigger(ch)) {
                requestAtCursor(s, ce, .trigger_character, ch);
                g.requestRender();
                return;
            }
        }
    }

    // B) Menu is already open (or awaiting response) on the same line and at/after prefix_start.
    if ((ac.open or ac.pending_request_id != null) and ls == ac.line_start and cur >= ac.prefix_start) {
        if (cur == ac.prefix_start) {
            // Backspaced to the start of the token: keep open only if preceded by a trigger character.
            const before: ?u8 = if (cur > ls) text[cur - 1] else null;
            if (before != null and s.lsp.capabilities.isCompletionTrigger(before.?)) {
                if (ac.open) {
                    rebuildMatches(ac, "");
                    ac.open = ac.count > 0;
                    g.requestRender();
                }
                return;
            }
            reset(ac);
            lsp_client.cancelCompletion();
            return;
        }

        if (prev_ch != null and isIdentChar(prev_ch.?)) {
            const live_prefix = text[ac.prefix_start..cur];
            if (ac.open) {
                rebuildMatches(ac, live_prefix);
                if (ac.count > 0) {
                    if (raw.is_incomplete or raw.truncated) {
                        requestAtCursor(s, ce, if (raw.is_incomplete) .incomplete else .invoked, null);
                    }
                    g.requestRender();
                    return;
                }
                if (raw.is_incomplete or raw.truncated) {
                    requestAtCursor(s, ce, if (raw.is_incomplete) .incomplete else .invoked, null);
                    g.requestRender();
                    return;
                }
                ac.open = false;
                g.requestRender();
                return;
            }
            // Still waiting on an in-flight request from a shorter prefix:
            // supersede it with the updated prefix so the server filters on the full token.
            requestAtCursor(s, ce, .invoked, null);
            return;
        }

        // Typed a non-identifier boundary character (space, `;`, `(`, `,`, etc.).
        reset(ac);
        lsp_client.cancelCompletion();
        return;
    }

    // C) Menu was closed: auto-trigger when typing an identifier at the end of a token.
    if (s.settings.lsp_autocomplete and prev_ch != null and isIdentChar(prev_ch.?) and cur > prev_cursor) {
        const at_token_end = cur == text.len or !isIdentChar(text[cur]);
        if (at_token_end) {
            const tok_start = identifierStart(text, cur);
            if (cur > tok_start and !std.ascii.isDigit(text[tok_start])) {
                requestAtCursor(s, ce, .invoked, null);
                g.requestRender();
                return;
            }
        }
    }

    if (ac.open or ac.pending_request_id != null) {
        reset(ac);
        lsp_client.cancelCompletion();
    }
}

fn requestAtCursor(
    s: *AppState,
    ce: *CodeEditorState,
    trigger_kind: features.TriggerKind,
    trigger_char: ?u8,
) void {
    const ac = &s.autocomplete;
    const path = s.lsp.activePath();
    if (path.len == 0) return;

    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const ls = lineStart(text, cur);
    const pref_start = if (trigger_kind == .trigger_character) cur else identifierStart(text, cur);
    const pos = protocol.byteOffsetToPosition(text, cur);

    const req_id = lsp_client.requestCompletion(s, path, text, ta.revision, pos, trigger_kind, trigger_char) orelse return;
    ac.pending_request_id = req_id;
    ac.requested_editor = @intFromPtr(ce);
    ac.requested_revision = ta.revision;
    ac.prefix_start = pref_start;
    ac.line_start = ls;
}

/// Accepts completion `index` (from Enter, Tab, or clicking a row), replacing
/// the typed prefix or LSP `textEdit.range` and keeping undo history intact.
pub fn pick(s: *AppState, g: *gooey.Window, index: u32) void {
    const ac = &s.autocomplete;
    if (!ac.open or index >= ac.count) return;
    const ce = s.editor(g) orelse {
        reset(ac);
        return;
    };
    const item = itemAt(index);
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const range = replacementRange(text, ac.prefix_start, cur, item);

    ta.select(range.start, range.end);
    ta.insertText(item.insertText()) catch {};

    ac.dismissed_revision = ta.revision;
    ac.seen_revision = ta.revision;
    ac.seen_cursor = ta.cursor_byte;
    reset(ac);
    lsp_client.cancelCompletion();
    s.tabs.focus = true;
    g.requestRender();
}

pub fn select(ac: *Autocomplete, index: u32) void {
    if (ac.count == 0) return;
    ac.selected = index % ac.count;
    ac.list.scrollToItem(ac.selected, .nearest);
}

pub fn move(ac: *Autocomplete, delta: i32) void {
    if (ac.count == 0) return;
    const n: i32 = @intCast(ac.count);
    const cur: i32 = @intCast(ac.selected);
    const next = @mod(cur + delta, n);
    select(ac, @intCast(next));
}

/// Part of `Window.key_capture`: handles Ctrl+Space trigger, keyboard navigation
/// (↑/↓, Ctrl+N/P, PageUp/PageDown, Tab/Enter, Esc), click-outside dismissal,
/// and scrolling over the popover without scrolling the code editor underneath.
pub fn capture(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const ac = &s.autocomplete;

    switch (event) {
        .mouse_down => |ev| {
            if (!ac.open) return false;
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            const in_menu = ac.menu_rect.contains(px, py);
            const in_doc = ac.has_doc and ac.doc_rect.contains(px, py);
            if (!in_menu and !in_doc) {
                reset(ac);
                lsp_client.cancelCompletion();
                g.requestRender();
            }
            return false;
        },
        .scroll => |ev| {
            if (!ac.open or ac.count == 0) return false;
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!ac.menu_rect.contains(px, py)) return false;
            const dir: f32 = if (builtin.os.tag == .macos) -1.0 else 1.0;
            ac.list.scrollBy(@as(f32, @floatCast(ev.delta.y)) * dir);
            g.requestRender();
            return true;
        },
        .key_down => |k| {
            const ce = s.editor(g) orelse return false;
            if (!ce.isFocused()) return false;

            // Manual trigger: Ctrl+Space.
            if (k.key == .space and k.modifiers.ctrl and !k.modifiers.cmd and !k.modifiers.alt) {
                if (s.lsp.status == .ready and s.lsp.capabilities.completion and
                    (!s.settings.vim_mode or vim.vim.mode == .insert))
                {
                    ac.dismissed_revision = null;
                    requestAtCursor(s, ce, .invoked, null);
                    g.requestRender();
                    return true;
                }
                return false;
            }

            if (!ac.open or ac.count == 0) return false;
            if (k.modifiers.cmd or k.modifiers.alt) return false;

            const ctrl = k.modifiers.ctrl;
            switch (k.key) {
                .down => {
                    if (ctrl) return false;
                    move(ac, 1);
                },
                .up => {
                    if (ctrl) return false;
                    move(ac, -1);
                },
                .n => {
                    if (!ctrl) return false;
                    move(ac, 1);
                },
                .p => {
                    if (!ctrl) return false;
                    move(ac, -1);
                },
                .page_down => {
                    const step: u32 = @min(max_visible_rows, ac.count -| 1);
                    select(ac, @min(ac.selected + step, ac.count -| 1));
                },
                .page_up => {
                    select(ac, ac.selected -| max_visible_rows);
                },
                .tab, .@"return", .keypad_enter => {
                    if (ctrl) return false;
                    pick(s, g, ac.selected);
                    return true;
                },
                .escape => {
                    ac.dismissed_revision = ce.text_area.revision;
                    reset(ac);
                    lsp_client.cancelCompletion();
                },
                else => return false,
            }
            g.requestRender();
            return true;
        },
        else => return false,
    }
}

// =============================================================================
// Filtering, ranking, and character-level match highlighting
// =============================================================================

pub fn rebuildMatches(ac: *Autocomplete, query: []const u8) void {
    prefix_len = @min(query.len, prefix_buf.len);
    @memcpy(prefix_buf[0..prefix_len], query[0..prefix_len]);
    const q = prefix_buf[0..prefix_len];

    var count: usize = 0;
    for (raw.slice(), 0..) |*item, idx| {
        const sc = matchScore(item, q) orelse continue;
        matches[count] = .{ .index = @intCast(idx), .score = sc };
        count += 1;
    }

    std.sort.pdq(Match, matches[0..count], {}, struct {
        fn lessThan(_: void, a: Match, b: Match) bool {
            if (a.score != b.score) return a.score > b.score;
            const ia = &raw.items[a.index];
            const ib = &raw.items[b.index];
            const ord = std.mem.order(u8, ia.sortText(), ib.sortText());
            if (ord != .eq) return ord == .lt;
            return a.index < b.index;
        }
    }.lessThan);

    ac.count = @intCast(count);
    ac.list.setItemCount(ac.count);
    ac.selected = 0;
    if (ac.count > 0) ac.list.scrollToTop();
}

/// Computes match positions within `label` for highlighting matched characters.
/// Prefers exact/case-insensitive prefixes, then camelCase / snake_case boundaries.
pub fn matchPositions(label: []const u8, query: []const u8, out: []u16) ?[]u16 {
    if (query.len == 0) return out[0..0];
    if (query.len > out.len or query.len > label.len or label.len > std.math.maxInt(u16)) return null;

    // Fast path: direct prefix match (`Han` -> `[0, 1, 2]` in `Handle`).
    if (std.ascii.eqlIgnoreCase(label[0..query.len], query)) {
        for (0..query.len) |i| out[i] = @intCast(i);
        return out[0..query.len];
    }

    // Prefer a contiguous substring starting on a word boundary (e.g. `Han` in `httpHandle` -> `[4, 5, 6]`).
    var start: usize = 1;
    while (start + query.len <= label.len) : (start += 1) {
        if (isWordBoundary(label, start) and std.ascii.eqlIgnoreCase(label[start .. start + query.len], query)) {
            for (0..query.len) |i| out[i] = @intCast(start + i);
            return out[0..query.len];
        }
    }

    // General subsequence match, preferring boundary hits when the remainder still fits.
    var pos: usize = 0;
    for (query, 0..) |q, k| {
        const ql = std.ascii.toLower(q);
        var chosen: ?usize = null;
        var scan = pos;
        while (scan < label.len) : (scan += 1) {
            if (std.ascii.toLower(label[scan]) != ql) continue;
            if (chosen == null) chosen = scan;
            if (scan == 0 or isWordBoundary(label, scan)) {
                if (isSubsequence(label[scan + 1 ..], query[k + 1 ..])) {
                    chosen = scan;
                    break;
                }
            }
        }
        const hit = chosen orelse return null;
        out[k] = @intCast(hit);
        pos = hit + 1;
    }
    return out[0..query.len];
}

pub fn matchScore(item: *const features.CompletionItem, query: []const u8) ?i32 {
    const internal_penalty: i32 = if (item.isInternalPackage()) -500 else 0;
    if (query.len == 0) return internal_penalty;

    const target = item.filterText();
    var buf: [128]u16 = undefined;
    const hits = matchPositions(target, query, &buf) orelse return null;

    var sc: i32 = internal_penalty - @as(i32, @intCast(@min(target.len, 160)));
    // Exact or case-insensitive prefix gets strong priority.
    if (query.len <= target.len and std.ascii.eqlIgnoreCase(target[0..query.len], query)) {
        sc += 200;
        if (std.mem.eql(u8, target[0..query.len], query)) sc += 40;
    }
    for (hits, 0..) |p, k| {
        sc += 12;
        if (p == 0 or isWordBoundary(target, p)) sc += 18;
        if (k > 0 and hits[k - 1] + 1 == p) sc += 20;
        if (target[p] == query[k]) sc += 4;
    }
    return sc;
}

pub const ByteRange = struct { start: usize, end: usize };

/// Computes the byte range `[start, end)` in `text` to replace when accepting `item`.
pub fn replacementRange(text: []const u8, prefix_start: usize, cursor_byte: usize, item: *const features.CompletionItem) ByteRange {
    const cur = @min(cursor_byte, text.len);
    const fallback_start = @min(prefix_start, cur);
    if (item.has_edit_range) {
        const s = @min(protocol.positionToByteOffset(text, item.edit_range.start), text.len);
        const e_raw = @min(protocol.positionToByteOffset(text, item.edit_range.end), text.len);
        // If the user typed extra prefix chars after the request was sent, cover up to cursor.
        const e = @max(e_raw, cur);
        if (s <= e) return .{ .start = s, .end = e };
    }
    return .{ .start = fallback_start, .end = cur };
}

pub fn identifierStart(text: []const u8, cursor_byte: usize) usize {
    var pos = @min(cursor_byte, text.len);
    const ls = lineStart(text, pos);
    while (pos > ls and isIdentChar(text[pos - 1])) : (pos -= 1) {}
    return pos;
}

pub fn lineStart(text: []const u8, offset: usize) usize {
    const clamped = @min(offset, text.len);
    return if (std.mem.lastIndexOfScalar(u8, text[0..clamped], '\n')) |nl| nl + 1 else 0;
}

pub fn isIdentChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn isWordBoundary(text: []const u8, p: usize) bool {
    if (p == 0) return true;
    const prev = text[p - 1];
    return prev == '_' or prev == '-' or prev == '.' or prev == '/' or prev == ' ' or prev == ':' or
        (std.ascii.isLower(prev) and std.ascii.isUpper(text[p]));
}

fn isSubsequence(text: []const u8, query: []const u8) bool {
    var i: usize = 0;
    for (query) |q| {
        const ql = std.ascii.toLower(q);
        while (i < text.len and std.ascii.toLower(text[i]) != ql) i += 1;
        if (i == text.len) return false;
        i += 1;
    }
    return true;
}

test "matchPositions highlights prefix, camelCase boundary, and fuzzy matches" {
    var buf: [16]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2 }, matchPositions("Handle", "Han", &buf).?);
    try std.testing.expectEqualSlices(u16, &.{ 4, 5, 6 }, matchPositions("httpHandle", "Han", &buf).?);
    try std.testing.expectEqualSlices(u16, &.{ 3, 9 }, matchPositions("MaxHeaderBytes", "hb", &buf).?);
    try std.testing.expectEqual(@as(?[]u16, null), matchPositions("Handle", "xyz", &buf));
}

test "rebuildMatches ranks exact prefix above boundary and internal items" {
    const a = std.testing.allocator;
    const json =
        \\{"jsonrpc":"2.0","id":1,"result":{"items":[
        \\  {"label":"httpHandle","kind":15,"detail":"snippet"},
        \\  {"label":"HandlerInternal","kind":7,"detail":"com.sun.internal.Handler"},
        \\  {"label":"Handle","kind":2,"detail":"func(string, Handler)"},
        \\  {"label":"HandlerConfig","kind":22,"detail":"struct"}
        \\]}}
    ;
    try features.parseCompletionFilteredInto(a, json, "Han", &raw);
    var ac = Autocomplete{};
    rebuildMatches(&ac, "Han");
    try std.testing.expectEqual(@as(u32, 4), ac.count);
    try std.testing.expectEqualStrings("Handle", itemAt(0).displayName());
    try std.testing.expectEqualStrings("HandlerConfig", itemAt(1).displayName());
    try std.testing.expectEqualStrings("httpHandle", itemAt(2).displayName());
    try std.testing.expectEqualStrings("HandlerInternal", itemAt(3).displayName());
}

test "replacementRange handles typed prefix and textEdit range" {
    const text = "srv.Han";
    var plain = features.CompletionItem{};
    plain.label_len = 6;
    @memcpy(plain.label_buf[0..6], "Handle");
    const r1 = replacementRange(text, identifierStart(text, text.len), text.len, &plain);
    try std.testing.expectEqual(@as(usize, 4), r1.start);
    try std.testing.expectEqual(@as(usize, 7), r1.end);

    var edited = plain;
    edited.has_edit_range = true;
    edited.edit_range = .{
        .start = .{ .line = 0, .character = 4 },
        .end = .{ .line = 0, .character = 6 },
    };
    // Even if textEdit.end was at char 6 (when user had typed "Ha") and cursor is now 7 ("Han"), covers up to 7.
    const r2 = replacementRange(text, 4, 7, &edited);
    try std.testing.expectEqual(@as(usize, 4), r2.start);
    try std.testing.expectEqual(@as(usize, 7), r2.end);
}

test "accepting a completion into CodeEditorState updates text and supports undo" {
    const a = std.testing.allocator;
    var editor = CodeEditorState.init(a, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();

    try editor.setText("srv.Han");
    editor.clearHistory();
    editor.text_area.select(null, 7);

    const json =
        \\{"jsonrpc":"2.0","id":7,"result":{"isIncomplete":false,"items":[
        \\  {"label":"Handler","kind":8,"detail":"type interface","documentation":{"kind":"markdown","value":"Handles HTTP requests."}},
        \\  {"label":"Handle","kind":2,"detail":"func(string, Handler)","insertText":"Handle(${1:pattern}, ${2:h})"}
        \\]}}
    ;
    try features.parseCompletionFilteredInto(a, json, "Han", &raw);
    var ac = Autocomplete{};
    ac.prefix_start = identifierStart(editor.getText(), editor.getCursorByte());
    rebuildMatches(&ac, "Han");
    ac.open = ac.count > 0;

    // `Handle` (shorter exact prefix) ranks first; navigate down to `Handler` and back up to `Handle`.
    try std.testing.expectEqualStrings("Handle", itemAt(ac.selected).displayName());
    move(&ac, 1);
    try std.testing.expectEqualStrings("Handler", itemAt(ac.selected).displayName());
    try std.testing.expectEqualStrings("Handles HTTP requests.", itemAt(ac.selected).doc());
    move(&ac, -1);
    try std.testing.expectEqualStrings("Handle", itemAt(ac.selected).displayName());

    // Apply selected item directly via replacementRange + insertText, then verify Undo.
    const item = itemAt(ac.selected);
    const range = replacementRange(editor.getText(), ac.prefix_start, editor.getCursorByte(), item);
    editor.text_area.select(range.start, range.end);
    try editor.text_area.insertText(item.insertText());
    try std.testing.expectEqualStrings("srv.Handle(pattern, h)", editor.getText());

    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("srv.Han", editor.getText());
}
