//! Floating Problems popover anchored above the footer's right side.
//! Pure neutral Light/Dark card matching the autocomplete popover geometry
//! (10px outer radius, 4px inset, 6px concentric selected row, semantic color on icons only).

const std = @import("std");
const gooey = @import("gooey");
const components = @import("gooey-components");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const protocol = @import("../lsp/protocol.zig");
const problems = @import("problems.zig");
const diag_overlay = @import("../editor/diagnostics_overlay.zig");
const icons = @import("../ui/icons.zig");
const IconView = @import("../ui/icon_view.zig").IconView;

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const Svg = components.Svg;
const Lucide = components.Lucide;

const outer_radius: f32 = 10;
const inset_pad: f32 = 4;
const row_radius: f32 = 6;
const row_height: f32 = problems.row_height;
const row_gap: f32 = problems.row_gap;
const card_width: f32 = 460;
const header_height: f32 = 30;
const scrollbar_size: f32 = 5;

pub const ProblemsView = struct {
    window_width: f32,
    window_height: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        problems.sync(s);
        if (!s.problems.open) return;

        const diags = s.lsp.activeDiagnosticsList();
        if (diags.len == 0) return;

        const visible: u32 = @min(@as(u32, @intCast(diags.len)), problems.max_visible_rows);
        const rows_f: f32 = @floatFromInt(visible);
        const gaps_f: f32 = @floatFromInt(visible -| 1);
        const list_h = rows_f * row_height + gaps_f * row_gap + 2 * inset_pad;
        const total_h = 2 + header_height + 1 + list_h;
        const w = @min(card_width, @max(260, self.window_width - 24));
        const x = @max(12, self.window_width - w - theme.inset);
        const y = @max(12, self.window_height - theme.footer_height - total_h - 6);

        s.problems.rect = .{ .x = x, .y = y, .w = w, .h = total_h };
        s.problems.footer_y = self.window_height - theme.footer_height;

        const c = theme.color;
        const bg: Color = if (c.dark) Color.hex(0x1c1c1f) else Color.hex(0xffffff);
        const border: Color = if (c.dark) Color.hex(0x2d2c32) else Color.hex(0xe2e2e5);
        const shadow = ui.ShadowConfig{
            .blur_radius = 24,
            .offset_y = 8,
            .color = if (c.dark) Color.rgba(0, 0, 0, 0.55) else Color.rgba(0, 0, 0, 0.14),
        };

        cx.render(ui.box(.{
            .width = w,
            .height = total_h,
            .background = bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = border,
            .shadow = shadow,
            .floating = .{
                .attach_to_parent = false,
                .element_anchor = .left_top,
                .parent_anchor = .left_top,
                .offset_x = x,
                .offset_y = y,
                .z_index = 150,
            },
        }, .{
            Header{ .count = diags.len, .summary = s.lsp.activeDiagnostics() },
            ui.box(.{ .fill_width = true, .height = 1, .background = border }, .{}),
            List{ .height = list_h, .list = &s.problems.list },
        }));
    }
};

const Header = struct {
    count: usize,
    summary: protocol.DiagnosticsSummary,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        cx.render(ui.box(.{
            .fill_width = true,
            .height = header_height,
            .direction = .row,
            .alignment = .{ .main = .space_between, .cross = .center },
            .padding = .{ .symmetric = .{ .x = 10, .y = 0 } },
        }, .{
            ui.text("Problems", .{ .size = 12, .weight = .semibold, .color = c.foreground }),
            ui.textFmt("{d} shown", .{self.count}, .{ .size = 11, .mono = true, .color = c.muted }),
        }));
    }
};

const List = struct {
    height: f32,
    list: *gooey.widgets.UniformListState,

    pub fn render(self: @This(), cx: *Cx) void {
        cx.lists.uniform("lsp-problems-list", self.list, .{
            .fill_width = true,
            .height = self.height,
            .padding = .{ .all = inset_pad },
            .gap = row_gap,
            .thumb_color = theme.color.scrollbar,
            .scrollbar_size = scrollbar_size,
        }, Row.render);
    }
};

const Row = struct {
    fn render(index: u32, cx: *Cx) void {
        const s = cx.state(AppState);
        const diags = s.lsp.activeDiagnosticsList();
        if (index >= diags.len) return;
        const d = &diags[index];
        const c = theme.color;
        const is_selected = s.problems.kbd and index == s.problems.selected;

        const row_id = cx.idFor(null);
        const hovered = cx.window().isHoveredOrDescendant(row_id.id);
        const hover_bg: Color = if (c.dark) Color.hex(0x232328) else Color.hex(0xf7f7f8);
        const bg = if (hovered or is_selected) hover_bg else Color.transparent;
        const sev_col = diag_overlay.severityColor(d.severity);

        const has_scroll = diags.len > problems.max_visible_rows;
        const pad_right: f32 = 8 + (if (has_scroll) scrollbar_size + 4 else 0);
        const inner_w = s.problems.rect.w - 2 - 2 * inset_pad - 8 - pad_right;
        const msg_max_w = @max(80, inner_w - 14 - 8 - 64);

        var msg_buf: [164]u8 = undefined;
        const msg = fitUi(&msg_buf, cx, d.message(), msg_max_w);

        cx.render(ui.box_with_layout_id(row_id, .{
            .fill_width = true,
            .height = row_height,
            .direction = .row,
            .alignment = .{ .main = .space_between, .cross = .center },
            .padding = .{ .each = .{ .top = 0, .right = pad_right, .bottom = 0, .left = 8 } },
            .gap = 8,
            .corner_radius = row_radius,
            .background = bg,
            .cursor = .pointer,
            .on_click_handler = cx.commandWith(index, problems.pick),
        }, .{
            ui.box(.{
                .direction = .row,
                .alignment = .{ .cross = .center },
                .gap = 8,
            }, .{
                ui.when(d.severity == .err, .{
                    Svg{ .path = Lucide.circle_x, .size = 13, .no_fill = true, .stroke_color = sev_col, .stroke_width = 1.8 },
                }),
                ui.when(d.severity != .err, .{
                    IconView{ .icon = icons.problems, .size = 13, .color = sev_col },
                }),
                ui.text(msg, .{ .size = 12, .color = c.foreground }),
            }),
            ui.textFmt("Ln {d}:{d}", .{ d.line + 1, d.character + 1 }, .{ .size = 11, .mono = true, .color = c.muted }),
        }));
    }
};

fn fitUi(buf: []u8, cx: *Cx, text: []const u8, max_w: f32) []const u8 {
    if (text.len == 0 or max_w <= 0) return "";
    if (measureUi(cx, text) <= max_w) return text;
    const ellipsis = "…";
    const ell_w = measureUi(cx, ellipsis);
    if (ell_w >= max_w or buf.len < ellipsis.len) return "";
    const budget = max_w - ell_w;

    var lo: usize = 0;
    var hi = @min(text.len, buf.len - ellipsis.len);
    while (hi - lo > 1) {
        var mid = (lo + hi) / 2;
        while (mid > lo and (text[mid] & 0xc0) == 0x80) mid -= 1;
        if (mid == lo) break;
        if (measureUi(cx, text[0..mid]) <= budget) lo = mid else hi = mid;
    }
    while (lo > 0 and (text[lo] & 0xc0) == 0x80) lo -= 1;
    @memcpy(buf[0..lo], text[0..lo]);
    @memcpy(buf[lo .. lo + ellipsis.len], ellipsis);
    return buf[0 .. lo + ellipsis.len];
}

fn measureUi(cx: *Cx, text: []const u8) f32 {
    if (text.len == 0) return 0;
    const m = cx.measureText(text, .{ .font_size = 12 }) catch return 0;
    return m.width;
}
