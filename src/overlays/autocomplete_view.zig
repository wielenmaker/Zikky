//! Vela LSP Autocomplete popover & optional companion documentation card.
//!
//! Follows the exact Nordic Blueprint / Deep Blueprint design spec:
//! - Concentric corners: 10px outer shell, 4px inset, 6px active row radius.
//! - Row metrics: 28px height, 2px gap, 8px horizontal padding, 14px duotone icon, 8px gap.
//! - Text-column anchoring: shifted 34px left of the typed prefix's X origin
//!   (4 + 8 + 14 + 8) so completion labels align directly underneath typed characters.
//! - Zero extra chrome: no left selection bar, no dropdown footer, neutral surfaces only.

const std = @import("std");
const gooey = @import("gooey");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const features = @import("../lsp/features.zig");
const autocomplete = @import("autocomplete.zig");
const icons = @import("../ui/icons.zig");
const IconView = @import("../ui/icon_view.zig").IconView;

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const TextSystem = gooey.text.TextSystem;

// Exact VelaAutocompleteMetrics
pub const outer_radius: f32 = 10;
pub const inset_pad: f32 = 4;
pub const active_row_radius: f32 = 6; // 10 - 4 concentric
pub const row_height: f32 = autocomplete.row_height; // 28
pub const row_gap: f32 = autocomplete.row_gap; // 2
pub const row_pad_x: f32 = 8;
pub const icon_size: f32 = 14;
pub const icon_label_gap: f32 = 8;
pub const doc_gap: f32 = 6;
pub const code_well_radius: f32 = 6;
/// Shift left from typed prefix X: 4 (inset) + 8 (row pad) + 14 (icon) + 8 (gap) = 34pt.
pub const text_column_offset: f32 = inset_pad + row_pad_x + icon_size + icon_label_gap;

pub const menu_width: f32 = 328;
pub const doc_width: f32 = 280;
const edge_margin: f32 = 8;
const vertical_gap: f32 = 4;
const scrollbar_size: f32 = 5;

const Surface = struct {
    popover_bg: Color,
    popover_border: Color,
    selected_bg: Color,
    selected_border: Color,
    hover_bg: Color,
    code_well_bg: Color,
    code_well_border: Color,
    fg: Color,
    match_fg: Color,
    unmatched_fg: Color,
    muted: Color,
    shadow: ui.ShadowConfig,
};

/// Pure neutral Light (white/gray) & Dark (neutral dark gray) surfaces.
/// Semantic color lives strictly on the completion kind icon.
fn surface(is_dark: bool) Surface {
    return if (is_dark) .{
        .popover_bg = Color.hex(0x1c1c1f),
        .popover_border = Color.hex(0x2d2c32),
        .selected_bg = Color.hex(0x2a2a2f),
        .selected_border = Color.hex(0x3a3a42),
        .hover_bg = Color.hex(0x232328),
        .code_well_bg = Color.hex(0x161619),
        .code_well_border = Color.hex(0x2a2a30),
        .fg = Color.hex(0xe8e7ec),
        .match_fg = Color.hex(0xffffff),
        .unmatched_fg = Color.hex(0x9a99a4),
        .muted = Color.hex(0x8d8b97),
        .shadow = .{ .blur_radius = 28, .offset_y = 10, .color = Color.rgba(0, 0, 0, 0.55) },
    } else .{
        .popover_bg = Color.hex(0xffffff),
        .popover_border = Color.hex(0xe2e2e5),
        .selected_bg = Color.hex(0xf2f2f4),
        .selected_border = Color.hex(0xdcdce0),
        .hover_bg = Color.hex(0xf7f7f8),
        .code_well_bg = Color.hex(0xf6f6f7),
        .code_well_border = Color.hex(0xe4e4e7),
        .fg = Color.hex(0x1f1f23),
        .match_fg = Color.hex(0x111114),
        .unmatched_fg = Color.hex(0x6e6d76),
        .muted = Color.hex(0x76757f),
        .shadow = .{ .blur_radius = 24, .offset_y = 8, .color = Color.rgba(0, 0, 0, 0.12) },
    };
}

/// Official LSP 3.17 CompletionItemKind -> Deep Blueprint semantic ink color.
pub fn kindColor(kind: features.CompletionKind, is_dark: bool) Color {
    const hex: u32 = if (is_dark) switch (kind) {
        .text, .unit, .file, .folder, .other => 0x8A96A8,
        .method, .function => 0x529CF5,
        .constructor => 0x428CE8,
        .field => 0x5A9BD1,
        .variable => 0x64A2D6,
        .reference => 0x5299D4,
        .class, .struct_type => 0xDCA43E,
        .module => 0xCFA355,
        .event => 0xE6B44C,
        .interface => 0x3FB0BF,
        .property => 0x4CB8C7,
        .type_parameter => 0x39A3B3,
        .value, .snippet => 0x42B087,
        .enum_type, .enum_member => 0xE37E4B,
        .constant => 0xDF7240,
        .keyword, .operator, .color => 0xD9685B,
    } else switch (kind) {
        .text, .unit, .file, .folder, .other => 0x495363,
        .method, .function => 0x134E9E,
        .constructor => 0x0E3F82,
        .field => 0x1D4E70,
        .variable => 0x19486B,
        .reference => 0x16527A,
        .class, .struct_type => 0x7A5108,
        .module => 0x6B4C14,
        .event => 0x8A5D0A,
        .interface => 0x125766,
        .property => 0x175C6E,
        .type_parameter => 0x0F4F5C,
        .value, .snippet => 0x1A5943,
        .enum_type, .enum_member => 0x8C3D18,
        .constant => 0x873514,
        .keyword, .operator, .color => 0x7D2D24,
    };
    return Color.hex(hex);
}

/// Official LSP 3.17 CompletionItemKind -> Vela 24x24 duotone glyph.
pub fn kindIcon(kind: features.CompletionKind) icons.Icon {
    return switch (kind) {
        .text, .other => icons.completion.text,
        .method => icons.completion.method,
        .function => icons.completion.function,
        .constructor => icons.completion.constructor,
        .field => icons.completion.field,
        .variable => icons.completion.variable,
        .class => icons.completion.class,
        .interface => icons.completion.interface,
        .module => icons.completion.module,
        .property => icons.completion.property,
        .unit => icons.completion.unit,
        .value => icons.completion.value,
        .enum_type => icons.completion.@"enum",
        .keyword => icons.completion.keyword,
        .snippet => icons.completion.snippet,
        .color => icons.completion.color,
        .file => icons.completion.file,
        .reference => icons.completion.reference,
        .folder => icons.completion.folder,
        .enum_member => icons.completion.enum_member,
        .constant => icons.completion.constant,
        .struct_type => icons.completion.@"struct",
        .event => icons.completion.event,
        .operator => icons.completion.operator,
        .type_parameter => icons.completion.type_parameter,
    };
}

pub const Placement = struct {
    menu_x: f32,
    menu_y: f32,
    menu_w: f32,
    menu_h: f32,
    list_h: f32,
    show_doc: bool,
    doc_on_left: bool,
    doc_x: f32,
    doc_y: f32,
    doc_w: f32,
    container_x: f32,
};

pub fn computePlacement(
    token_x: f32,
    line_top_y: f32,
    line_bottom_y: f32,
    window_w: f32,
    window_h: f32,
    item_count: u32,
    want_doc: bool,
) Placement {
    const visible_rows: u32 = @min(@max(item_count, 1), autocomplete.max_visible_rows);
    const rows_f: f32 = @floatFromInt(visible_rows);
    const gaps_f: f32 = @floatFromInt(visible_rows -| 1);
    const list_h = rows_f * row_height + gaps_f * row_gap + 2 * inset_pad;
    const menu_h = list_h + 2; // 1px top + 1px bottom border
    const menu_w = @min(menu_width, @max(180, window_w - 2 * edge_margin));

    // Align completion label directly beneath the typed prefix (34px left shift).
    const ideal_x = token_x - text_column_offset;
    const max_x = @max(edge_margin, window_w - menu_w - edge_margin);
    const menu_x = std.math.clamp(ideal_x, edge_margin, max_x);

    // Prefer below the active line; flip above if bottom would collide with footer.
    const bottom_limit = window_h - theme.footer_height - edge_margin;
    const below_y = line_bottom_y + vertical_gap;
    const menu_y = if (below_y + menu_h <= bottom_limit)
        @max(edge_margin, below_y)
    else
        @max(edge_margin, line_top_y - vertical_gap - menu_h);

    const space_right = window_w - edge_margin - (menu_x + menu_w + doc_gap);
    const space_left = menu_x - doc_gap - edge_margin;
    const show_doc = want_doc and (space_right >= 180 or space_left >= 180);
    const doc_on_left = show_doc and space_right < doc_width and space_left > space_right;
    const avail_doc = if (doc_on_left) space_left else space_right;
    const actual_doc_w = if (show_doc) @min(doc_width, avail_doc) else 0;
    const doc_x = if (!show_doc)
        menu_x
    else if (doc_on_left)
        menu_x - doc_gap - actual_doc_w
    else
        menu_x + menu_w + doc_gap;

    return .{
        .menu_x = menu_x,
        .menu_y = menu_y,
        .menu_w = menu_w,
        .menu_h = menu_h,
        .list_h = list_h,
        .show_doc = show_doc,
        .doc_on_left = doc_on_left,
        .doc_x = doc_x,
        .doc_y = menu_y,
        .doc_w = actual_doc_w,
        .container_x = if (show_doc and doc_on_left) doc_x else menu_x,
    };
}

pub const AutocompleteView = struct {
    window_width: f32,
    window_height: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const ac = &s.autocomplete;
        if (!ac.open or ac.count == 0) return;

        const ce = s.editor(cx.window()) orelse return;
        const ta = &ce.text_area;
        if (ta.line_height <= 0) return;

        const text = ta.getText();
        const pref_byte = @min(ac.prefix_start, text.len);
        const row = ta.lineForOffset(pref_byte);
        const row_start = ta.lineStartOffset(row);
        const row_content = ta.lineContent(row);
        const col = @min(pref_byte -| row_start, row_content.len);

        const pref_w = measureEditorMono(cx.window().resources.text_system, row_content[0..col]);
        const token_x = ta.bounds.x - ta.scroll_offset_x + pref_w;
        const line_top_y = ta.bounds.y + @as(f32, @floatFromInt(row)) * ta.line_height - ta.scroll_offset_y;
        const line_bottom_y = line_top_y + ta.line_height;

        const sel_item = autocomplete.selectedItem(ac);
        const want_doc = if (sel_item) |item|
            item.doc().len > 0 or item.detail().len > 0
        else
            false;

        const p = computePlacement(
            token_x,
            line_top_y,
            line_bottom_y,
            self.window_width,
            self.window_height,
            ac.count,
            want_doc,
        );

        ac.menu_rect = .{ .x = p.menu_x, .y = p.menu_y, .w = p.menu_w, .h = p.menu_h };
        ac.has_doc = p.show_doc;
        ac.doc_rect = if (p.show_doc) .{ .x = p.doc_x, .y = p.doc_y, .w = p.doc_w, .h = p.menu_h } else .{};

        cx.render(ui.box(.{
            .direction = .row,
            .alignment = .{ .cross = .start },
            .gap = doc_gap,
            .floating = .{
                .attach_to_parent = false,
                .element_anchor = .left_top,
                .parent_anchor = .left_top,
                .offset_x = p.container_x,
                .offset_y = p.menu_y,
                .z_index = 120,
            },
        }, .{
            ui.when(p.show_doc and p.doc_on_left, .{DocCard{ .width = p.doc_w, .item = sel_item.? }}),
            MenuCard{ .width = p.menu_w, .height = p.menu_h, .list_height = p.list_h },
            ui.when(p.show_doc and !p.doc_on_left, .{DocCard{ .width = p.doc_w, .item = sel_item.? }}),
        }));
    }
};

const MenuCard = struct {
    width: f32,
    height: f32,
    list_height: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const ac = &cx.state(AppState).autocomplete;
        const surf = surface(theme.color.dark);
        cx.render(ui.box(.{
            .width = self.width,
            .height = self.height,
            .background = surf.popover_bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = surf.popover_border,
            .shadow = surf.shadow,
        }, .{
            MenuList{ .height = self.list_height, .list = &ac.list },
        }));
    }
};

const MenuList = struct {
    height: f32,
    list: *gooey.widgets.UniformListState,

    pub fn render(self: @This(), cx: *Cx) void {
        cx.lists.uniform("lsp-autocomplete-list", self.list, .{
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
        const ac = &s.autocomplete;
        if (index >= ac.count) return;
        const item = autocomplete.itemAt(index);
        const is_selected = index == ac.selected;
        const is_dark = theme.color.dark;
        const surf = surface(is_dark);
        const k_color = kindColor(item.kind, is_dark);

        const row_id = cx.idFor(null);
        const hovered = cx.window().isHoveredOrDescendant(row_id.id);
        const bg = if (is_selected) surf.selected_bg else if (hovered) surf.hover_bg else Color.transparent;
        const border = if (is_selected) surf.selected_border else Color.transparent;

        // Compute text budgets so label and detail never collide or sit under the scrollbar.
        const has_scroll = ac.count > autocomplete.max_visible_rows;
        const pad_right: f32 = row_pad_x + (if (has_scroll) scrollbar_size + 4 else 0);
        const inner_w = ac.menu_rect.w - 2 - 2 * inset_pad - row_pad_x - pad_right - 2;
        const avail_text = @max(60, inner_w - icon_size - icon_label_gap);

        const raw_meta = item.displayMeta();
        const raw_label = item.displayName();

        var meta_buf: [68]u8 = undefined;
        var label_buf: [100]u8 = undefined;

        const max_meta_w: f32 = if (raw_meta.len > 0) @min(116, avail_text * 0.40) else 0;
        const meta_text = if (raw_meta.len > 0) fitMono(&meta_buf, cx, raw_meta, max_meta_w) else "";
        const meta_w = if (meta_text.len > 0) measureUiMono(cx, meta_text) + 8 else 0;
        const max_label_w = @max(48, avail_text - meta_w);
        const label_text = fitMono(&label_buf, cx, raw_label, max_label_w);

        cx.render(ui.box_with_layout_id(row_id, .{
            .fill_width = true,
            .height = row_height,
            .direction = .row,
            .alignment = .{ .main = .space_between, .cross = .center },
            .padding = .{ .each = .{ .top = 0, .right = pad_right, .bottom = 0, .left = row_pad_x } },
            .gap = 8,
            .corner_radius = active_row_radius,
            .background = bg,
            .border_width = .{ .all = 1 },
            .border_color = border,
            .cursor = .pointer,
            .on_click_handler = cx.commandWith(index, autocomplete.pick),
        }, .{
            ui.box(.{
                .direction = .row,
                .alignment = .{ .cross = .center },
                .gap = icon_label_gap,
            }, .{
                IconView{ .icon = kindIcon(item.kind), .size = icon_size, .color = k_color },
                MatchedLabel{
                    .label = label_text,
                    .query = autocomplete.prefix(),
                    .match_color = surf.match_fg,
                    .unmatched_color = surf.unmatched_fg,
                    .fg = surf.fg,
                },
            }),
            ui.when(meta_text.len > 0, .{
                ui.text(meta_text, .{
                    .size = 12,
                    .mono = true,
                    .color = surf.muted.withAlpha(if (is_selected) 0.95 else 0.72),
                }),
            }),
        }));
    }
};

/// Renders the completion label in monospace with neutral gray/white contrast
/// for matched vs unmatched characters (semantic color stays on the icon only).
const MatchedLabel = struct {
    label: []const u8,
    query: []const u8,
    match_color: Color,
    unmatched_color: Color,
    fg: Color,

    pub fn render(self: @This(), cx: *Cx) void {
        var pos_buf: [128]u16 = undefined;
        const hits = if (self.query.len > 0)
            autocomplete.matchPositions(self.label, self.query, &pos_buf) orelse pos_buf[0..0]
        else
            pos_buf[0..0];

        if (hits.len == 0) {
            cx.render(ui.text(self.label, .{ .size = 12, .mono = true, .color = self.fg }));
            return;
        }
        cx.render(ui.box(.{ .direction = .row, .alignment = .{ .cross = .center } }, .{
            MatchRuns{
                .label = self.label,
                .hits = hits,
                .match_color = self.match_color,
                .fg = self.unmatched_color,
            },
        }));
    }
};

const MatchRuns = struct {
    label: []const u8,
    hits: []const u16,
    match_color: Color,
    fg: Color,

    pub fn render(self: @This(), cx: *Cx) void {
        var i: usize = 0;
        var k: usize = 0;
        while (i < self.label.len) {
            const matched = k < self.hits.len and self.hits[k] == i;
            var j = i + 1;
            if (matched) {
                k += 1;
                while (k < self.hits.len and self.hits[k] == j) : (j += 1) k += 1;
                cx.render(ui.text(self.label[i..j], .{
                    .size = 12,
                    .mono = true,
                    .weight = .semibold,
                    .color = self.match_color,
                }));
            } else {
                const stop = if (k < self.hits.len) @min(@as(usize, self.hits[k]), self.label.len) else self.label.len;
                j = @max(j, stop);
                cx.render(ui.text(self.label[i..j], .{
                    .size = 12,
                    .mono = true,
                    .color = self.fg,
                }));
            }
            i = j;
        }
    }
};

/// Detached companion documentation & signature card (6px gap, 10px radius, 6px code well).
const DocCard = struct {
    width: f32,
    item: *const features.CompletionItem,

    pub fn render(self: @This(), cx: *Cx) void {
        const is_dark = theme.color.dark;
        const surf = surface(is_dark);
        const k_color = kindColor(self.item.kind, is_dark);
        const sig = if (self.item.detail().len > 0) self.item.detail() else self.item.displayMeta();
        const doc_text = self.item.doc();

        const kind_name = self.item.kind.name();
        const kind_w = measureMonoAt(cx, kind_name, 11);
        const header_name_max = @max(48, self.width - 22 - icon_size - 6 - 8 - kind_w);
        var name_buf: [100]u8 = undefined;
        const header_name = fitMono(&name_buf, cx, self.item.displayName(), header_name_max);
        // Card border (2) + card padding (20) + well border (2) + well padding (16) = 40.
        const well_text_max = @max(60, self.width - 40);

        cx.render(ui.box(.{
            .width = self.width,
            .background = surf.popover_bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = surf.popover_border,
            .shadow = surf.shadow,
            .padding = .{ .all = 10 },
            .gap = 8,
        }, .{
            // Header row: kind icon + symbol name + muted kind label
            ui.box(.{
                .fill_width = true,
                .direction = .row,
                .alignment = .{ .main = .space_between, .cross = .center },
                .gap = 6,
            }, .{
                ui.box(.{
                    .direction = .row,
                    .alignment = .{ .cross = .center },
                    .gap = 6,
                }, .{
                    IconView{ .icon = kindIcon(self.item.kind), .size = icon_size, .color = k_color },
                    ui.text(header_name, .{ .size = 12, .mono = true, .weight = .semibold, .color = surf.fg }),
                }),
                ui.text(kind_name, .{ .size = 11, .mono = true, .color = surf.muted }),
            }),
            // Recessed 6px-radius signature well (breaks long unbroken FQNs/signatures cleanly)
            ui.when(sig.len > 0, .{
                ui.box(.{
                    .fill_width = true,
                    .background = surf.code_well_bg,
                    .border_width = .{ .all = 1 },
                    .border_color = surf.code_well_border,
                    .corner_radius = code_well_radius,
                    .padding = .{ .symmetric = .{ .x = 8, .y = 6 } },
                    .gap = 2,
                }, .{
                    WrappedMono{ .text = sig, .max_width = well_text_max, .size = 11, .color = surf.fg },
                }),
            }),
            // Documentation prose
            ui.when(doc_text.len > 0, .{
                ui.text(doc_text, .{
                    .size = 12,
                    .color = surf.muted,
                    .wrap = .words,
                }),
            }),
        }));
    }
};

/// Wraps monospace signatures cleanly even when they contain long unbroken
/// dotted identifiers (e.g. `javax.print.attribute.PrintServiceAttributeSet`).
const WrappedMono = struct {
    text: []const u8,
    max_width: f32,
    size: u16,
    color: Color,

    pub fn render(self: @This(), cx: *Cx) void {
        var rest = self.text;
        var lines_drawn: usize = 0;
        const max_lines: usize = 4;
        while (rest.len > 0 and lines_drawn < max_lines) : (lines_drawn += 1) {
            const size_f: f32 = @floatFromInt(self.size);
            if (measureMonoAt(cx, rest, size_f) <= self.max_width) {
                cx.render(ui.text(rest, .{ .size = self.size, .mono = true, .color = self.color }));
                return;
            }
            if (lines_drawn + 1 == max_lines) {
                var buf: [100]u8 = undefined;
                const fitted = fitMonoAt(&buf, cx, rest, self.max_width, size_f);
                cx.render(ui.text(fitted, .{ .size = self.size, .mono = true, .color = self.color }));
                return;
            }
            const split = findWrapSplit(cx, rest, self.max_width, size_f);
            cx.render(ui.text(rest[0..split], .{ .size = self.size, .mono = true, .color = self.color }));
            rest = std.mem.trimStart(u8, rest[split..], " ");
        }
    }
};

fn findWrapSplit(cx: *Cx, text: []const u8, max_w: f32, font_size: f32) usize {
    // Binary search max prefix that fits within max_w.
    var lo: usize = 1;
    var hi = text.len;
    while (lo < text.len and (text[lo] & 0xc0) == 0x80) lo += 1;
    while (hi - lo > 1) {
        var mid = (lo + hi) / 2;
        while (mid > lo and (text[mid] & 0xc0) == 0x80) mid -= 1;
        if (mid == lo) break;
        if (measureMonoAt(cx, text[0..mid], font_size) <= max_w) lo = mid else hi = mid;
    }
    while (lo < text.len and (text[lo] & 0xc0) == 0x80) lo += 1;

    // Prefer breaking right after a separator (`.`, `,`, `(`, `:`, `/`, ` `) in the second half.
    const min_sep = lo / 2;
    var i = lo;
    while (i > min_sep) : (i -= 1) {
        const ch = text[i - 1];
        if (ch == ' ' or ch == '.' or ch == ',' or ch == '(' or ch == ':' or ch == '/') {
            return i;
        }
    }
    return @max(1, lo);
}

fn measureEditorMono(ts: *TextSystem, text: []const u8) f32 {
    if (text.len == 0) return 0;
    ts.useFont(TextSystem.font_id_mono);
    defer ts.useFont(0);
    return ts.measureText(text) catch 0;
}

fn measureUiMono(cx: *Cx, text: []const u8) f32 {
    return measureMonoAt(cx, text, 12.0);
}

fn measureMonoAt(cx: *Cx, text: []const u8, font_size: f32) f32 {
    if (text.len == 0) return 0;
    const ts = cx.window().resources.text_system;
    ts.useFont(TextSystem.font_id_mono);
    defer ts.useFont(0);
    const metrics = ts.getMetrics() orelse return 0;
    const raw_w = ts.measureText(text) catch return 0;
    return if (metrics.point_size > 0) raw_w * (font_size / metrics.point_size) else raw_w;
}

/// Truncates `text` to fit `max_w` at 12px mono, appending `…` on a UTF-8 codepoint boundary.
fn fitMono(buf: []u8, cx: *Cx, text: []const u8, max_w: f32) []const u8 {
    return fitMonoAt(buf, cx, text, max_w, 12.0);
}

fn fitMonoAt(buf: []u8, cx: *Cx, text: []const u8, max_w: f32, font_size: f32) []const u8 {
    if (text.len == 0 or max_w <= 0) return "";
    if (measureMonoAt(cx, text, font_size) <= max_w) return text;
    const ellipsis = "…";
    const ell_w = measureMonoAt(cx, ellipsis, font_size);
    if (ell_w >= max_w or buf.len < ellipsis.len) return "";
    const budget = max_w - ell_w;

    var lo: usize = 0;
    var hi = @min(text.len, buf.len - ellipsis.len);
    while (hi - lo > 1) {
        var mid = (lo + hi) / 2;
        while (mid > lo and (text[mid] & 0xc0) == 0x80) mid -= 1;
        if (mid == lo) break;
        if (measureMonoAt(cx, text[0..mid], font_size) <= budget) lo = mid else hi = mid;
    }
    while (lo > 0 and (text[lo] & 0xc0) == 0x80) lo -= 1;
    @memcpy(buf[0..lo], text[0..lo]);
    @memcpy(buf[lo .. lo + ellipsis.len], ellipsis);
    return buf[0 .. lo + ellipsis.len];
}

test "computePlacement aligns text column 34px left, flips near bottom, and places doc card" {
    // Standard placement below line with room on right for doc card.
    const p1 = computePlacement(200, 100, 118, 1280, 820, 5, true);
    try std.testing.expectEqual(@as(f32, 200 - text_column_offset), p1.menu_x);
    try std.testing.expectEqual(@as(f32, 118 + vertical_gap), p1.menu_y);
    try std.testing.expectEqual(@as(f32, menu_width), p1.menu_w);
    // 5 rows * 28 + 4 gaps * 2 + 8 inset + 2 border = 158
    try std.testing.expectEqual(@as(f32, 158), p1.menu_h);
    try std.testing.expect(p1.show_doc);
    try std.testing.expect(!p1.doc_on_left);
    try std.testing.expectEqual(p1.menu_x + p1.menu_w + doc_gap, p1.doc_x);

    // Near bottom of window: flips above the active line.
    const p2 = computePlacement(200, 740, 758, 1280, 820, 6, false);
    try std.testing.expect(p2.menu_y + p2.menu_h <= 740);
    try std.testing.expect(!p2.show_doc);

    // Near right edge: doc card flips to the left of the menu.
    const p3 = computePlacement(1100, 100, 118, 1280, 820, 4, true);
    try std.testing.expect(p3.show_doc);
    try std.testing.expect(p3.doc_on_left);
    try std.testing.expectEqual(p3.doc_x, p3.container_x);
    try std.testing.expectEqual(p3.menu_x - doc_gap - p3.doc_w, p3.doc_x);

    // All 25 LSP completion kinds map to non-empty duotone icons.
    for (1..26) |k| {
        const kind = features.CompletionKind.fromInt(@intCast(k));
        try std.testing.expect(!kindIcon(kind).isEmpty());
    }
}
