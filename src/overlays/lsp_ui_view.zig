//! Floating neutral macOS UI cards for interactive LSP features:
//! - Unified Diagnostic + Symbol Hover card
//! - Definitions / References locations picker
//! - Code Actions / Quick Fix menu
//! - Inline Rename Symbol input popover

const std = @import("std");
const gooey = @import("gooey");
const components = @import("gooey-components");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const lsp = @import("../lsp/lsp.zig");
const lsp_ui = @import("lsp_ui.zig");
const diag_overlay = @import("../editor/diagnostics_overlay.zig");
const field = @import("../ui/field.zig");
const clickable = @import("../ui/clickable.zig");
const icons = @import("../ui/icons.zig");
const IconView = @import("../ui/icon_view.zig").IconView;

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const TextSystem = gooey.text.TextSystem;
const Svg = components.Svg;
const Lucide = components.Lucide;

const outer_radius: f32 = 10;
const inset_pad: f32 = 4;
const row_radius: f32 = 6;
const well_radius: f32 = 6;
const edge_margin: f32 = 10;
const scrollbar_size: f32 = 5;

const Surface = struct {
    bg: Color,
    border: Color,
    hover_bg: Color,
    well_bg: Color,
    well_border: Color,
    fg: Color,
    muted: Color,
    shadow: ui.ShadowConfig,
};

fn surface(is_dark: bool) Surface {
    return if (is_dark) .{
        .bg = Color.hex(0x1c1c1f),
        .border = Color.hex(0x2d2c32),
        .hover_bg = Color.hex(0x232328),
        .well_bg = Color.hex(0x161619),
        .well_border = Color.hex(0x2a2a30),
        .fg = Color.hex(0xe8e7ec),
        .muted = Color.hex(0x8d8b97),
        .shadow = .{ .blur_radius = 24, .offset_y = 8, .color = Color.rgba(0, 0, 0, 0.55) },
    } else .{
        .bg = Color.hex(0xffffff),
        .border = Color.hex(0xe2e2e5),
        .hover_bg = Color.hex(0xf7f7f8),
        .well_bg = Color.hex(0xf6f6f7),
        .well_border = Color.hex(0xe4e4e7),
        .fg = Color.hex(0x1f1f23),
        .muted = Color.hex(0x76757f),
        .shadow = .{ .blur_radius = 22, .offset_y = 6, .color = Color.rgba(0, 0, 0, 0.13) },
    };
}

pub const LspUiView = struct {
    window_width: f32,
    window_height: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const u = &cx.state(AppState).lsp_ui;
        if (u.hover_open and (u.hover_has_diag or u.hover_has_doc)) {
            const card = HoverCard{ .window_w = self.window_width, .window_h = self.window_height };
            card.render(cx);
        }
        if (u.locations_open) {
            const pop = LocationsPopover{ .window_w = self.window_width, .window_h = self.window_height };
            pop.render(cx);
        }
        if (u.actions_open) {
            const pop = CodeActionsPopover{ .window_w = self.window_width, .window_h = self.window_height };
            pop.render(cx);
        }
        if (u.rename_open) {
            const pop = RenamePopover{ .window_w = self.window_width, .window_h = self.window_height };
            pop.render(cx);
        }
    }
};

// =============================================================================
// 1. Unified Diagnostic + LSP Hover Card
// =============================================================================

const HoverCard = struct {
    window_w: f32,
    window_h: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const u = &s.lsp_ui;
        const surf = surface(theme.color.dark);
        const w: f32 = @min(420, @max(220, self.window_w - 2 * edge_margin));

        const doc = if (u.hover_has_doc) lsp_ui.hoverDoc() else "";
        const diag = if (u.hover_has_diag) lsp_ui.hoverDiagnostic() else null;

        // Split hover text into first line (signature well) and body prose if multiline.
        const split_doc = splitSignatureAndBody(doc);
        const sig = split_doc.sig;
        const body = split_doc.body;

        // Estimate card height for above/below flip decision.
        var est_h: f32 = 24;
        if (diag != null) est_h += 48;
        if (sig.len > 0) est_h += 38;
        if (body.len > 0) est_h += @min(140, @as(f32, @floatFromInt(@max(1, (body.len / 44) + 1))) * 17);
        const x = std.math.clamp(u.hover_anchor_x, edge_margin, @max(edge_margin, self.window_w - w - edge_margin));
        const place_above = (u.hover_anchor_top_y - 4 - est_h) >= theme.titlebar_height + 4;
        const offset_y = if (place_above) u.hover_anchor_top_y - 4 else u.hover_anchor_bottom_y + 4;

        const card_id = cx.idFor("lsp-hover-card");
        u.hover_card_id = card_id.id;
        const fallback_y = if (place_above) u.hover_anchor_top_y - 4 - est_h else offset_y;
        u.hover_rect = .{ .x = x, .y = fallback_y, .w = w, .h = est_h };
        const well_max_w = @max(80, w - 40);

        cx.render(ui.box_with_layout_id(card_id, .{
            .width = w,
            .background = surf.bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = surf.border,
            .shadow = surf.shadow,
            .padding = .{ .all = 10 },
            .gap = 8,
            .floating = .{
                .attach_to_parent = false,
                .element_anchor = if (place_above) .left_bottom else .left_top,
                .parent_anchor = .left_top,
                .offset_x = x,
                .offset_y = offset_y,
                .z_index = 115,
            },
        }, .{
            ui.when(diag != null, .{DiagSection{
                .diag = diag orelse lsp_ui.hoverDiagnostic(),
                .surf = surf,
                .can_quick_fix = s.lsp.capabilities.code_action,
            }}),
            ui.when(diag != null and doc.len > 0, .{
                ui.box(.{ .fill_width = true, .height = 1, .background = surf.border }, .{}),
            }),
            ui.when(sig.len > 0, .{
                ui.box(.{
                    .fill_width = true,
                    .background = surf.well_bg,
                    .border_width = .{ .all = 1 },
                    .border_color = surf.well_border,
                    .corner_radius = well_radius,
                    .padding = .{ .symmetric = .{ .x = 8, .y = 6 } },
                    .gap = 2,
                }, .{
                    WrappedMono{ .text = sig, .max_width = well_max_w, .size = 11, .color = surf.fg },
                }),
            }),
            ui.when(body.len > 0, .{
                ui.text(body, .{
                    .size = 12,
                    .color = surf.muted,
                    .wrap = .words,
                }),
            }),
        }));
    }
};

const DiagSection = struct {
    diag: *const @import("../lsp/protocol.zig").Diagnostic,
    surf: Surface,
    can_quick_fix: bool,

    pub fn render(self: @This(), cx: *Cx) void {
        const sev_col = diag_overlay.severityColor(self.diag.severity);
        const src = self.diag.source();
        const code = self.diag.code();
        cx.render(ui.box(.{ .fill_width = true, .gap = 5 }, .{
            ui.box(.{
                .fill_width = true,
                .direction = .row,
                .alignment = .{ .cross = .start },
                .gap = 7,
            }, .{
                ui.box(.{ .padding = .{ .each = .{ .top = 2, .right = 0, .bottom = 0, .left = 0 } } }, .{
                    ui.when(self.diag.severity == .err, .{
                        Svg{ .path = Lucide.circle_x, .size = 13, .no_fill = true, .stroke_color = sev_col, .stroke_width = 1.8 },
                    }),
                    ui.when(self.diag.severity != .err, .{
                        IconView{ .icon = icons.problems, .size = 13, .color = sev_col },
                    }),
                }),
                ui.box(.{ .grow_width = true }, .{
                    ui.text(self.diag.message(), .{
                        .size = 12,
                        .color = self.surf.fg,
                        .wrap = .words,
                    }),
                }),
            }),
            ui.when(src.len > 0 or code.len > 0 or self.can_quick_fix, .{
                ui.box(.{
                    .fill_width = true,
                    .direction = .row,
                    .alignment = .{ .main = .space_between, .cross = .center },
                }, .{
                    ui.box(.{ .direction = .row, .gap = 6 }, .{
                        ui.when(src.len > 0, .{ui.text(src, .{ .size = 10, .mono = true, .color = self.surf.muted })}),
                        ui.when(code.len > 0, .{ui.text(code, .{ .size = 10, .mono = true, .color = self.surf.muted })}),
                    }),
                    ui.when(self.can_quick_fix, .{
                        clickable.box(.{
                            .fill = self.surf.bg,
                            .hover = self.surf.hover_bg,
                            .on_click = cx.command(lsp_ui.codeActionsForHover),
                        }, .{
                            .height = 20,
                            .corner_radius = 5,
                            .border_width = .{ .all = 1 },
                            .border_color = self.surf.border,
                            .padding = .{ .symmetric = .{ .x = 6, .y = 0 } },
                            .alignment = .{ .main = .center, .cross = .center },
                            .cursor = .pointer,
                        }, .{
                            ui.text("Quick Fix ⌘.", .{ .size = 10, .mono = true, .color = self.surf.fg }),
                        }),
                    }),
                }),
            }),
        }));
    }
};

// =============================================================================
// 2. Locations Popover (Definitions / References)
// =============================================================================

const LocationsPopover = struct {
    window_w: f32,
    window_h: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const u = &s.lsp_ui;
        const locs = lsp_ui.locationsSlice();
        if (locs.len == 0) return;

        const surf = surface(theme.color.dark);
        const visible: u32 = @min(@as(u32, @intCast(locs.len)), lsp_ui.loc_max_visible);
        const rows_f: f32 = @floatFromInt(visible);
        const gaps_f: f32 = @floatFromInt(visible -| 1);
        const list_h = rows_f * lsp_ui.loc_row_height + gaps_f * lsp_ui.loc_row_gap + 2 * inset_pad;
        const header_h: f32 = 30;
        const total_h = 2 + header_h + 1 + list_h;
        const w: f32 = @min(560, @max(320, self.window_w - 40));
        const x = @max(edge_margin, (self.window_w - w) * 0.5);
        const y = @max(theme.titlebar_height + 16, @min(self.window_h * 0.24, self.window_h - theme.footer_height - total_h - 16));

        u.locations_rect = .{ .x = x, .y = y, .w = w, .h = total_h };

        cx.render(ui.box(.{
            .width = w,
            .height = total_h,
            .background = surf.bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = surf.border,
            .shadow = surf.shadow,
            .floating = .{
                .attach_to_parent = false,
                .element_anchor = .left_top,
                .parent_anchor = .left_top,
                .offset_x = x,
                .offset_y = y,
                .z_index = 145,
            },
        }, .{
            ui.box(.{
                .fill_width = true,
                .height = header_h,
                .direction = .row,
                .alignment = .{ .main = .space_between, .cross = .center },
                .padding = .{ .symmetric = .{ .x = 10, .y = 0 } },
            }, .{
                ui.text(u.locations_kind.title(), .{ .size = 12, .weight = .semibold, .color = surf.fg }),
                ui.textFmt("{d} found", .{locs.len}, .{ .size = 11, .mono = true, .color = surf.muted }),
            }),
            ui.box(.{ .fill_width = true, .height = 1, .background = surf.border }, .{}),
            LocationsList{ .height = list_h, .list = &u.locations_list },
        }));
    }
};

const LocationsList = struct {
    height: f32,
    list: *gooey.widgets.UniformListState,

    pub fn render(self: @This(), cx: *Cx) void {
        cx.lists.uniform("lsp-locations-list", self.list, .{
            .fill_width = true,
            .height = self.height,
            .padding = .{ .all = inset_pad },
            .gap = lsp_ui.loc_row_gap,
            .thumb_color = theme.color.scrollbar,
            .scrollbar_size = scrollbar_size,
        }, LocationRow.render);
    }
};

const LocationRow = struct {
    fn render(index: u32, cx: *Cx) void {
        const s = cx.state(AppState);
        const locs = lsp_ui.locationsSlice();
        if (index >= locs.len) return;
        const loc = &locs[index];
        const u = &s.lsp_ui;
        const surf = surface(theme.color.dark);
        const is_sel = u.locations_kbd and index == u.locations_selected;

        const row_id = cx.idFor(null);
        const hovered = cx.window().isHoveredOrDescendant(row_id.id);
        const bg = if (hovered or is_sel) surf.hover_bg else Color.transparent;

        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const canon = lsp.normalizePath(&path_buf, loc.uri());
        const display_path = relativeDisplay(s, canon);
        const preview = lsp_ui.locationPreview(index);

        const has_scroll = locs.len > lsp_ui.loc_max_visible;
        const pad_right: f32 = 8 + (if (has_scroll) scrollbar_size + 4 else 0);
        const inner_w = @max(120, u.locations_rect.w - 2 - 2 * inset_pad - 8 - pad_right);

        var path_fit_buf: [120]u8 = undefined;
        var prev_fit_buf: [124]u8 = undefined;
        const path_str = fitUi(&path_fit_buf, cx, display_path, @max(80, inner_w - 72), 11);
        const prev_str = fitMonoAt(&prev_fit_buf, cx, preview, inner_w, 11);

        cx.render(ui.box_with_layout_id(row_id, .{
            .fill_width = true,
            .height = lsp_ui.loc_row_height,
            .padding = .{ .each = .{ .top = 3, .right = pad_right, .bottom = 3, .left = 8 } },
            .gap = 1,
            .corner_radius = row_radius,
            .background = bg,
            .cursor = .pointer,
            .on_click_handler = cx.commandWith(index, lsp_ui.pickLocation),
        }, .{
            ui.box(.{
                .fill_width = true,
                .direction = .row,
                .alignment = .{ .main = .space_between, .cross = .center },
                .gap = 8,
            }, .{
                ui.text(path_str, .{ .size = 11, .color = surf.muted }),
                ui.textFmt("Ln {d}:{d}", .{ loc.range.start.line + 1, loc.range.start.character + 1 }, .{ .size = 10, .mono = true, .color = surf.muted }),
            }),
            ui.when(prev_str.len > 0, .{
                ui.text(prev_str, .{ .size = 11, .mono = true, .color = surf.fg }),
            }),
        }));
    }
};

// =============================================================================
// 3. Code Actions / Quick Fix Popover
// =============================================================================

const CodeActionsPopover = struct {
    window_w: f32,
    window_h: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const u = &s.lsp_ui;
        const actions = lsp_ui.codeActionsSlice();
        if (actions.len == 0) return;

        const surf = surface(theme.color.dark);
        const visible: u32 = @min(@as(u32, @intCast(actions.len)), lsp_ui.action_max_visible);
        const rows_f: f32 = @floatFromInt(visible);
        const gaps_f: f32 = @floatFromInt(visible -| 1);
        const list_h = rows_f * lsp_ui.action_row_height + gaps_f * lsp_ui.action_row_gap + 2 * inset_pad;
        const total_h = 2 + list_h;
        const w: f32 = @min(340, @max(220, self.window_w - 2 * edge_margin));
        const x = std.math.clamp(u.actions_anchor_x, edge_margin, @max(edge_margin, self.window_w - w - edge_margin));
        const below_y = u.actions_anchor_bottom_y + 4;
        const bottom_limit = self.window_h - theme.footer_height - edge_margin;
        const y = if (below_y + total_h <= bottom_limit)
            @max(edge_margin, below_y)
        else
            @max(edge_margin, u.actions_anchor_top_y - 4 - total_h);

        u.actions_rect = .{ .x = x, .y = y, .w = w, .h = total_h };

        cx.render(ui.box(.{
            .width = w,
            .height = total_h,
            .background = surf.bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = surf.border,
            .shadow = surf.shadow,
            .floating = .{
                .attach_to_parent = false,
                .element_anchor = .left_top,
                .parent_anchor = .left_top,
                .offset_x = x,
                .offset_y = y,
                .z_index = 140,
            },
        }, .{
            ActionsList{ .height = list_h, .list = &u.actions_list },
        }));
    }
};

const ActionsList = struct {
    height: f32,
    list: *gooey.widgets.UniformListState,

    pub fn render(self: @This(), cx: *Cx) void {
        cx.lists.uniform("lsp-code-actions-list", self.list, .{
            .fill_width = true,
            .height = self.height,
            .padding = .{ .all = inset_pad },
            .gap = lsp_ui.action_row_gap,
            .thumb_color = theme.color.scrollbar,
            .scrollbar_size = scrollbar_size,
        }, ActionRow.render);
    }
};

const ActionRow = struct {
    fn render(index: u32, cx: *Cx) void {
        const s = cx.state(AppState);
        const actions = lsp_ui.codeActionsSlice();
        if (index >= actions.len) return;
        const act = &actions[index];
        const u = &s.lsp_ui;
        const surf = surface(theme.color.dark);
        const is_sel = u.actions_kbd and index == u.actions_selected;

        const row_id = cx.idFor(null);
        const hovered = cx.window().isHoveredOrDescendant(row_id.id);
        const bg = if (hovered or is_sel) surf.hover_bg else Color.transparent;

        const has_scroll = actions.len > lsp_ui.action_max_visible;
        const pad_right: f32 = 8 + (if (has_scroll) scrollbar_size + 4 else 0);
        const max_w = @max(80, u.actions_rect.w - 2 - 2 * inset_pad - 8 - pad_right - 22);
        var title_buf: [128]u8 = undefined;
        const title = fitUi(&title_buf, cx, act.title, max_w, 12);

        cx.render(ui.box_with_layout_id(row_id, .{
            .fill_width = true,
            .height = lsp_ui.action_row_height,
            .direction = .row,
            .alignment = .{ .cross = .center },
            .padding = .{ .each = .{ .top = 0, .right = pad_right, .bottom = 0, .left = 8 } },
            .gap = 8,
            .corner_radius = row_radius,
            .background = bg,
            .cursor = .pointer,
            .on_click_handler = cx.commandWith(index, lsp_ui.pickCodeAction),
        }, .{
            IconView{ .icon = icons.completion.snippet, .size = 13, .color = theme.color.syntax.number },
            ui.text(title, .{ .size = 12, .color = surf.fg }),
        }));
    }
};

// =============================================================================
// 4. Inline Rename Symbol Popover
// =============================================================================

const RenamePopover = struct {
    window_w: f32,
    window_h: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const u = &s.lsp_ui;
        const surf = surface(theme.color.dark);
        const w: f32 = 260;
        const h: f32 = 38;
        const x = std.math.clamp(u.rename_anchor_x, edge_margin, @max(edge_margin, self.window_w - w - edge_margin));
        const below_y = u.rename_anchor_bottom_y + 4;
        const bottom_limit = self.window_h - theme.footer_height - edge_margin;
        const y = if (below_y + h <= bottom_limit)
            @max(edge_margin, below_y)
        else
            @max(edge_margin, u.rename_anchor_top_y - 4 - h);

        u.rename_rect = .{ .x = x, .y = y, .w = w, .h = h };

        cx.render(ui.box(.{
            .width = w,
            .height = h,
            .background = surf.bg,
            .corner_radius = outer_radius,
            .border_width = .{ .all = 1 },
            .border_color = surf.border,
            .shadow = surf.shadow,
            .direction = .row,
            .alignment = .{ .cross = .center },
            .padding = .{ .symmetric = .{ .x = 10, .y = 0 } },
            .gap = 6,
            .floating = .{
                .attach_to_parent = false,
                .element_anchor = .left_top,
                .parent_anchor = .left_top,
                .offset_x = x,
                .offset_y = y,
                .z_index = 145,
            },
        }, .{
            ui.box(.{ .grow_width = true }, .{
                field.bare(lsp_ui.rename_input_id, .{ .bind = &u.rename_query, .placeholder = "New name" }),
            }),
            ui.box(.{
                .height = 20,
                .alignment = .{ .main = .center, .cross = .center },
                .padding = .{ .symmetric = .{ .x = 6, .y = 0 } },
                .corner_radius = 5,
                .border_width = .{ .all = 1 },
                .border_color = surf.border,
            }, .{ui.text("↩", .{ .size = 11, .color = surf.muted })}),
        }));

        if (u.rename_focus) {
            u.rename_focus = false;
            cx.window().focusWidget(lsp_ui.rename_input_id);
        }
    }
};

// =============================================================================
// Text wrapping & formatting helpers
// =============================================================================

const SplitDoc = struct { sig: []const u8, body: []const u8 };

fn splitSignatureAndBody(doc: []const u8) SplitDoc {
    const trimmed = std.mem.trim(u8, doc, " \t\r\n");
    if (trimmed.len == 0) return .{ .sig = "", .body = "" };
    if (std.mem.indexOfScalar(u8, trimmed, '\n')) |nl| {
        const first = std.mem.trim(u8, trimmed[0..nl], " \t\r");
        const rest = std.mem.trim(u8, trimmed[nl + 1 ..], " \t\r\n");
        return .{ .sig = first, .body = rest };
    }
    return .{ .sig = trimmed, .body = "" };
}

fn relativeDisplay(s: *const AppState, canon_path: []const u8) []const u8 {
    if (!s.noFolder() and s.tree.node_count > 0) {
        var root_buf: [std.fs.max_path_bytes]u8 = undefined;
        const root = lsp.normalizePath(&root_buf, s.paths[0]);
        if (canon_path.len > root.len + 1 and std.mem.startsWith(u8, canon_path, root) and canon_path[root.len] == '/') {
            return canon_path[root.len + 1 ..];
        }
    }
    return std.fs.path.basename(canon_path);
}

const WrappedMono = struct {
    text: []const u8,
    max_width: f32,
    size: u16,
    color: Color,

    pub fn render(self: @This(), cx: *Cx) void {
        var rest = self.text;
        var lines_drawn: usize = 0;
        const max_lines: usize = 4;
        const size_f: f32 = @floatFromInt(self.size);
        while (rest.len > 0 and lines_drawn < max_lines) : (lines_drawn += 1) {
            if (measureMonoAt(cx, rest, size_f) <= self.max_width) {
                cx.render(ui.text(rest, .{ .size = self.size, .mono = true, .color = self.color }));
                return;
            }
            if (lines_drawn + 1 == max_lines) {
                var buf: [120]u8 = undefined;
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
    const min_sep = lo / 2;
    var i = lo;
    while (i > min_sep) : (i -= 1) {
        const ch = text[i - 1];
        if (ch == ' ' or ch == '.' or ch == ',' or ch == '(' or ch == ':' or ch == '/') return i;
    }
    return @max(1, lo);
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

fn fitUi(buf: []u8, cx: *Cx, text: []const u8, max_w: f32, font_size: f32) []const u8 {
    if (text.len == 0 or max_w <= 0) return "";
    if (measureUiAt(cx, text, font_size) <= max_w) return text;
    const ellipsis = "…";
    const ell_w = measureUiAt(cx, ellipsis, font_size);
    if (ell_w >= max_w or buf.len < ellipsis.len) return "";
    const budget = max_w - ell_w;

    var lo: usize = 0;
    var hi = @min(text.len, buf.len - ellipsis.len);
    while (hi - lo > 1) {
        var mid = (lo + hi) / 2;
        while (mid > lo and (text[mid] & 0xc0) == 0x80) mid -= 1;
        if (mid == lo) break;
        if (measureUiAt(cx, text[0..mid], font_size) <= budget) lo = mid else hi = mid;
    }
    while (lo > 0 and (text[lo] & 0xc0) == 0x80) lo -= 1;
    @memcpy(buf[0..lo], text[0..lo]);
    @memcpy(buf[lo .. lo + ellipsis.len], ellipsis);
    return buf[0 .. lo + ellipsis.len];
}

fn measureUiAt(cx: *Cx, text: []const u8, font_size: f32) f32 {
    if (text.len == 0) return 0;
    const m = cx.measureText(text, .{ .font_size = font_size }) catch return 0;
    return m.width;
}

test "splitSignatureAndBody separates signature well and prose cleanly" {
    const s1 = splitSignatureAndBody("void println(String x)\nPrints a line to stdout.");
    try std.testing.expectEqualStrings("void println(String x)", s1.sig);
    try std.testing.expectEqualStrings("Prints a line to stdout.", s1.body);

    const s2 = splitSignatureAndBody("  int count  ");
    try std.testing.expectEqualStrings("int count", s2.sig);
    try std.testing.expectEqualStrings("", s2.body);

    const s3 = splitSignatureAndBody("   ");
    try std.testing.expectEqualStrings("", s3.sig);
    try std.testing.expectEqualStrings("", s3.body);
}
