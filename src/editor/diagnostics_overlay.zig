//! Inline LSP diagnostics overlay for the code editor:
//! - Crisp wavy underlines under every visible diagnostic span (red error, amber warning, blue info).
//! - Subtle severity dots in the line-number gutter.
//! - Neutral floating active-line diagnostic pill at the bottom-right of the editor container
//!   when the cursor is on a line with a diagnostic (non-blocking, hidden under popovers).

const std = @import("std");
const gooey = @import("gooey");
const components = @import("gooey-components");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const protocol = @import("../lsp/protocol.zig");
const icons = @import("../ui/icons.zig");
const IconView = @import("../ui/icon_view.zig").IconView;

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const CodeEditorState = gooey.widgets.CodeEditorState;
const TextSystem = gooey.text.TextSystem;
const Svg = components.Svg;
const Lucide = components.Lucide;

pub fn severityColor(sev: protocol.Severity) Color {
    const c = theme.color;
    return switch (sev) {
        .err => c.syntax.removed,
        .warning => c.syntax.number,
        .info => c.syntax.link,
        .hint => c.muted,
    };
}

const PaintState = struct {
    ce: ?*CodeEditorState = null,
    diags: []const protocol.Diagnostic = &.{},
    cell_w: f32 = 8,
};

var paint_state = PaintState{};

pub const DiagnosticsOverlay = struct {
    container_w: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        if (!s.settings.lsp_diagnostics and !s.settings.lsp_diagnostic_pill) return;
        const diags = s.lsp.activeDiagnosticsList();
        if (diags.len == 0) return;

        const ce = s.editor(cx.window()) orelse return;
        const ta = &ce.text_area;
        if (ce.bounds.width <= 0 or ce.bounds.height <= 0 or ta.line_height <= 0) return;

        // 1. Non-blocking canvas aligned with the code editor for squiggles + gutter dots.
        if (s.settings.lsp_diagnostics) {
            paint_state = .{
                .ce = ce,
                .diags = diags,
                .cell_w = @max(6, s.cell_w),
            };
            cx.render(ui.box(.{
                .width = ce.bounds.width,
                .height = ce.bounds.height,
                .pointer_events = .none,
                .floating = .{
                    .attach_to_parent = false,
                    .element_anchor = .left_top,
                    .parent_anchor = .left_top,
                    .offset_x = ce.bounds.x,
                    .offset_y = ce.bounds.y,
                    .z_index = 2,
                },
            }, .{
                ui.canvas(ce.bounds.width, ce.bounds.height, paintDiagnostics),
            }));
        }

        // 2. Active-line diagnostic pill at bottom-right of the editor container when no overlay is up.
        if (s.settings.lsp_diagnostic_pill and !s.autocomplete.open and !s.problems.open and !s.lsp_ui.hover_open and !s.lsp_ui.hasModalPopover() and !s.find.open and !s.picker.open and !s.palette.open) {
            const cur_pos = protocol.byteOffsetToPosition(ta.getText(), ta.cursor_byte);
            if (s.lsp.activeDiagnosticAtLine(cur_pos.line)) |diag| {
                const pill = ActiveLinePill{ .diag = diag, .max_w = @min(520, @max(180, self.container_w - 32)) };
                pill.render(cx);
            }
        }
    }
};

fn paintDiagnostics(ctx: *ui.DrawContext) void {
    const ce = paint_state.ce orelse return;
    const diags = paint_state.diags;
    if (diags.len == 0) return;

    const ta = &ce.text_area;
    const text = ta.getText();
    const lh = ta.line_height;
    if (lh <= 0) return;

    const gutter_w: f32 = if (ce.show_line_numbers) ce.gutter_width else 0;
    const text_min_x: f32 = gutter_w;
    const text_max_x: f32 = @max(text_min_x, ce.bounds.width - 12);
    const max_y: f32 = ce.bounds.height;

    const ts = ctx.text_system;
    if (ts) |t| t.useFont(TextSystem.font_id_mono);
    defer if (ts) |t| t.useFont(0);

    // Track highest severity per visible visual row for gutter dots (avoid stacking dots).
    var seen_rows: [64]usize = undefined;
    var seen_sevs: [64]protocol.Severity = undefined;
    var seen_count: usize = 0;

    for (diags) |*d| {
        const start_byte = protocol.positionToByteOffset(text, .{ .line = d.line, .character = d.character });
        var end_byte = protocol.positionToByteOffset(text, .{ .line = d.end_line, .character = d.end_character });
        if (end_byte <= start_byte) {
            end_byte = extendWordEnd(text, start_byte);
        }

        const start_row = ta.lineForOffset(start_byte);
        const end_row = @min(ta.lineForOffset(end_byte), start_row + 4);
        const col = severityColor(d.severity);

        // Record gutter dot for start_row (keep highest severity).
        var found = false;
        for (seen_rows[0..seen_count], 0..) |r, idx| {
            if (r == start_row) {
                if (@intFromEnum(d.severity) < @intFromEnum(seen_sevs[idx])) {
                    seen_sevs[idx] = d.severity;
                }
                found = true;
                break;
            }
        }
        if (!found and seen_count < seen_rows.len) {
            seen_rows[seen_count] = start_row;
            seen_sevs[seen_count] = d.severity;
            seen_count += 1;
        }

        // Draw wavy underline across each affected visible row.
        var row = start_row;
        while (row <= end_row) : (row += 1) {
            const line_y = @as(f32, @floatFromInt(row)) * lh - ta.scroll_offset_y;
            if (line_y + lh < 0 or line_y > max_y) continue;

            const row_start = ta.lineStartOffset(row);
            const content = ta.lineContent(row);
            const row_end = row_start + content.len;

            const seg_start = if (row == start_row) @min(start_byte -| row_start, content.len) else 0;
            const seg_end = if (row == end_row) @min(end_byte -| row_start, content.len) else content.len;

            const row_x = gutter_w - ta.scroll_offset_x + ta.rowIndentX(row);
            const x0_unclipped = row_x + measureMono(ts, content[0..seg_start]);
            var x1_unclipped = if (seg_end > seg_start)
                row_x + measureMono(ts, content[0..seg_end])
            else
                x0_unclipped + paint_state.cell_w;

            // Ensure even single-char / EOL diagnostics have a visible underline.
            if (x1_unclipped - x0_unclipped < paint_state.cell_w) {
                x1_unclipped = x0_unclipped + paint_state.cell_w;
            }
            // Clamp end to line end when multi-line covers empty trailing line.
            if (row != start_row and row_end == row_start) continue;

            const x0 = std.math.clamp(x0_unclipped, text_min_x, text_max_x);
            const x1 = std.math.clamp(x1_unclipped, text_min_x, text_max_x);
            if (x1 - x0 < 2) continue;

            const wave_y = @min(max_y - 2, line_y + lh - 2.0);
            drawSquiggle(ctx, x0, x1, wave_y, col);
        }
    }

    // Draw gutter dots on the left margin of the line-number column.
    if (ce.show_line_numbers and gutter_w >= 20) {
        const dot_x: f32 = 8.0;
        for (seen_rows[0..seen_count], seen_sevs[0..seen_count]) |row, sev| {
            const line_y = @as(f32, @floatFromInt(row)) * lh - ta.scroll_offset_y;
            const cy = line_y + lh * 0.5;
            if (cy < 3 or cy > max_y - 3) continue;
            ctx.fillCircle(dot_x, cy, 2.5, severityColor(sev));
        }
    }
}

fn drawSquiggle(ctx: *ui.DrawContext, x0: f32, x1: f32, y: f32, color: Color) void {
    const step: f32 = 2.5;
    const amp: f32 = 1.1;
    var pts: [128][2]f32 = undefined;
    var n: usize = 0;
    var x = x0;
    var up = false;
    while (x < x1 and n < pts.len - 1) : (x += step) {
        pts[n] = .{ x, y + (if (up) -amp else amp) };
        n += 1;
        up = !up;
    }
    if (n < pts.len) {
        pts[n] = .{ x1, y + (if (up) -amp else amp) };
        n += 1;
    }
    if (n >= 2) {
        ctx.polylineClipped(pts[0..n], 1.25, color);
    }
}

fn extendWordEnd(text: []const u8, start: usize) usize {
    if (start >= text.len) return text.len;
    var i = start;
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_')) : (i += 1) {}
    if (i > start) return i;
    if (text[start] != '\n' and text[start] != '\r') {
        const seq = std.unicode.utf8ByteSequenceLength(text[start]) catch 1;
        return @min(text.len, start + seq);
    }
    return start;
}

fn measureMono(ts: ?*TextSystem, slice: []const u8) f32 {
    if (slice.len == 0) return 0;
    const t = ts orelse return @as(f32, @floatFromInt(slice.len)) * paint_state.cell_w;
    return t.measureText(slice) catch @as(f32, @floatFromInt(slice.len)) * paint_state.cell_w;
}

const ActiveLinePill = struct {
    diag: *const protocol.Diagnostic,
    max_w: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const bg: Color = if (c.dark) Color.hex(0x1c1c1f) else Color.hex(0xffffff);
        const border: Color = if (c.dark) Color.hex(0x2d2c32) else Color.hex(0xe2e2e5);
        const fg: Color = if (c.dark) Color.hex(0xe8e7ec) else Color.hex(0x1f1f23);
        const sev_col = severityColor(self.diag.severity);
        const raw_msg = self.diag.message();
        if (raw_msg.len == 0) return;

        // Keep the bottom-right diagnostic pill strictly single-line with clean ellipsis truncation.
        const text_max_w = @max(60, self.max_w - 22 - 13 - 8);
        var msg_buf: [200]u8 = undefined;
        const msg = fitSingleLine(&msg_buf, cx, raw_msg, text_max_w, 12);

        cx.render(ui.box(.{
            .max_width = self.max_w,
            .background = bg,
            .corner_radius = 8,
            .border_width = .{ .all = 1 },
            .border_color = border,
            .shadow = .{ .blur_radius = 16, .offset_y = 4, .color = c.card_shadow.withAlpha(if (c.dark) 0.45 else 0.14) },
            .direction = .row,
            .alignment = .{ .cross = .center },
            .padding = .{ .symmetric = .{ .x = 10, .y = 6 } },
            .gap = 8,
            .pointer_events = .none,
            .floating = .{
                .element_anchor = .right_bottom,
                .parent_anchor = .right_bottom,
                .offset_x = -12,
                .offset_y = -10,
                .z_index = 8,
            },
        }, .{
            ui.when(self.diag.severity == .err, .{
                Svg{ .path = Lucide.circle_x, .size = 13, .no_fill = true, .stroke_color = sev_col, .stroke_width = 1.8 },
            }),
            ui.when(self.diag.severity != .err, .{
                IconView{ .icon = icons.problems, .size = 13, .color = sev_col },
            }),
            ui.text(msg, .{
                .size = 12,
                .color = fg,
            }),
        }));
    }
};

fn measureUiAt(cx: *Cx, text: []const u8, font_size: f32) f32 {
    if (text.len == 0) return 0;
    const ts = cx.window().resources.text_system;
    ts.useFont(0);
    const metrics = ts.getMetrics() orelse return 0;
    const raw_w = ts.measureText(text) catch return 0;
    return if (metrics.point_size > 0) raw_w * (font_size / metrics.point_size) else raw_w;
}

fn fitSingleLine(buf: []u8, cx: *Cx, raw: []const u8, max_w: f32, font_size: f32) []const u8 {
    // Collapse newlines to spaces so multi-line diagnostic messages stay single-line in the pill.
    var clean_buf: [256]u8 = undefined;
    var clean_len: usize = 0;
    for (raw) |ch| {
        if (clean_len >= clean_buf.len) break;
        clean_buf[clean_len] = if (ch == '\n' or ch == '\r' or ch == '\t') ' ' else ch;
        clean_len += 1;
    }
    const text = clean_buf[0..clean_len];
    if (text.len == 0 or max_w <= 0) return "";
    if (measureUiAt(cx, text, font_size) <= max_w) {
        const n = @min(text.len, buf.len);
        @memcpy(buf[0..n], text[0..n]);
        return buf[0..n];
    }
    const ellipsis = "…";
    const ell_w = measureUiAt(cx, ellipsis, font_size);
    const budget = @max(0, max_w - ell_w);
    var lo: usize = 0;
    var hi = @min(text.len, buf.len -| ellipsis.len);
    while (lo < hi) {
        var mid = (lo + hi + 1) / 2;
        while (mid > lo and (text[mid] & 0xc0) == 0x80) mid -= 1;
        if (mid == lo) break;
        if (measureUiAt(cx, text[0..mid], font_size) <= budget) lo = mid else hi = mid - 1;
    }
    while (lo > 0 and (text[lo] & 0xc0) == 0x80) lo -= 1;
    const trimmed = std.mem.trimEnd(u8, text[0..lo], " ");
    const cap = @min(trimmed.len, buf.len -| ellipsis.len);
    @memcpy(buf[0..cap], trimmed[0..cap]);
    @memcpy(buf[cap .. cap + ellipsis.len], ellipsis);
    return buf[0 .. cap + ellipsis.len];
}

test "extendWordEnd expands zero-width diagnostic spans cleanly" {
    const code = "final class Foo {}";
    try std.testing.expectEqual(@as(usize, 5), extendWordEnd(code, 0));
    try std.testing.expectEqual(@as(usize, 15), extendWordEnd(code, 12));
    try std.testing.expectEqual(@as(usize, 17), extendWordEnd(code, 16));
    try std.testing.expectEqual(@as(usize, code.len), extendWordEnd(code, code.len));
}
