//! Calm status footer beneath the editor/terminal cards:
//! - Left: live Vim mode badge, pending count/operator/key sequence, active Vim search,
//!   and logical cursor position (`Ln X, Col Y`).
//! - Right: diagnostic error/warning counts (when present), LSP server & status indicator,
//!   and active file language.

const std = @import("std");
const gooey = @import("gooey");
const components = @import("gooey-components");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const tabs = @import("tabs.zig");
const vim = @import("../vim/vim.zig");
const lsp = @import("../lsp/lsp.zig");
const lsp_client = @import("../lsp/client.zig");
const problems = @import("../overlays/problems.zig");
const clickable = @import("../ui/clickable.zig");
const icons = @import("../ui/icons.zig");
const IconView = @import("../ui/icon_view.zig").IconView;

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const Svg = components.Svg;
const Lucide = components.Lucide;

pub const CursorPos = struct {
    line: usize = 1,
    col: usize = 1,
    selected: usize = 0,
};

/// Logical 1-based line, UTF-8 character column, and selected character count.
pub fn cursorPos(text: []const u8, cursor: usize, anchor: ?usize) CursorPos {
    const pos = @min(cursor, text.len);
    const prefix = text[0..pos];
    const line = std.mem.count(u8, prefix, "\n") + 1;
    const line_start = if (std.mem.lastIndexOfScalar(u8, prefix, '\n')) |nl| nl + 1 else 0;
    const col = utf8Count(prefix[line_start..]) + 1;
    const selected = if (anchor) |a| blk: {
        const clamped = @min(a, text.len);
        const lo = @min(clamped, pos);
        const hi = @max(clamped, pos);
        break :blk utf8Count(text[lo..hi]);
    } else 0;
    return .{ .line = line, .col = col, .selected = selected };
}

fn utf8Count(bytes: []const u8) usize {
    var n: usize = 0;
    for (bytes) |b| if ((b & 0xc0) != 0x80) {
        n += 1;
    };
    return n;
}

/// Formats the LSP label for the right side of the footer (status is shown by beacon color).
pub fn formatLspLabel(buf: []u8, view: lsp.StatusView) []const u8 {
    _ = buf;
    return if (view.server_name.len > 0) view.server_name else "LSP";
}

/// Formats an active Vim `/` or `?` search snippet, truncated to fit cleanly.
pub fn formatVimSearch(buf: []u8, backward: bool, query: []const u8) []const u8 {
    if (buf.len == 0) return "";
    buf[0] = if (backward) '?' else '/';
    const max_q = @min(query.len, @min(@as(usize, 24), buf.len - 1));
    @memcpy(buf[1 .. 1 + max_q], query[0..max_q]);
    return buf[0 .. 1 + max_q];
}

pub const Footer = struct {
    width: f32,
    left: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const pos = readCursor(s, cx.window());
        const vim_st = vim.currentStatus();
        const lsp_view = s.lsp.statusView();
        const lsp_enabled = s.settings.lsp_enabled and (lsp_view.server_name.len == 0 or s.settings.lspServerEnabled(lsp_view.server_name));

        cx.render(ui.box(.{
            .width = self.width,
            .height = theme.footer_height,
            .direction = .row,
            .alignment = .{ .main = .space_between, .cross = .center },
            .padding = .{ .each = .{
                .top = 0,
                .right = theme.inset,
                .bottom = 0,
                .left = self.left,
            } },
        }, .{
            Left{ .vim_enabled = s.settings.vim_mode, .vim_st = vim_st, .vim_search_open = s.find.open and s.find.vim, .vim_search_back = s.find.backward, .vim_search_query = s.find.query, .pos = pos },
            Right{ .view = lsp_view, .enabled = lsp_enabled, .notice = s.lsp_ui.notice() },
        }));
    }
};

fn readCursor(s: *AppState, g: *gooey.Window) CursorPos {
    if (s.editor(g)) |ce| {
        return cursorPos(ce.text_area.getText(), ce.text_area.cursor_byte, ce.text_area.selection_anchor);
    }
    if (s.tabs.active()) |t| {
        const offset = if (t.pending) |p| p.cursor else 0;
        return cursorPos(t.source, offset, null);
    }
    return cursorPos(tabs.scratch, 0, null);
}

const Left = struct {
    vim_enabled: bool,
    vim_st: vim.Status,
    vim_search_open: bool,
    vim_search_back: bool,
    vim_search_query: []const u8,
    pos: CursorPos,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const pending = self.vim_st.pending();
        var search_buf: [32]u8 = undefined;
        const search = if (self.vim_search_open) formatVimSearch(&search_buf, self.vim_search_back, self.vim_search_query) else "";

        const display = resolveVimDisplay(self.vim_st, self.vim_search_open);

        cx.render(ui.box(.{
            .direction = .row,
            .alignment = .{ .cross = .center },
            .gap = 8,
        }, .{
            ui.when(self.vim_enabled, .{
                VimBadge{ .display = display },
                ui.when(pending.len > 0, .{
                    ui.box(.{
                        .height = 18,
                        .corner_radius = 5,
                        .background = if (c.dark) Color.hex(0x1c1c1f) else Color.hex(0xffffff),
                        .border_width = .{ .all = 1 },
                        .border_color = if (c.dark) Color.rgba(1, 1, 1, 0.10) else Color.rgba(0, 0, 0, 0.09),
                        .padding = .{ .symmetric = .{ .x = 5, .y = 0 } },
                        .alignment = .{ .main = .center, .cross = .center },
                    }, .{
                        ui.textFmt("{s}", .{pending}, .{ .size = 10, .color = c.foreground, .weight = .medium, .mono = true }),
                    }),
                }),
                ui.when(search.len > 0, .{
                    ui.textFmt("{s}", .{search}, .{ .size = 11, .color = c.muted, .mono = true }),
                }),
                Separator{},
            }),
            if (self.pos.selected == 0)
                ui.textFmt("Ln {d}, Col {d}", .{ self.pos.line, self.pos.col }, .{ .size = 11, .color = c.muted, .mono = true })
            else
                ui.textFmt("Ln {d}, Col {d} ({d} sel)", .{ self.pos.line, self.pos.col, self.pos.selected }, .{ .size = 11, .color = c.muted, .mono = true }),
        }));
    }
};

pub const VimDisplayMode = enum {
    normal,
    insert,
    visual,
    visual_line,
    operator,
    replace,
    command,

    pub fn icon(self: VimDisplayMode) icons.Icon {
        return switch (self) {
            .normal => icons.vim.normal,
            .insert => icons.vim.insert,
            .visual => icons.vim.visual,
            .visual_line => icons.vim.visual_line,
            .operator => icons.vim.operator,
            .replace => icons.vim.replace,
            .command => icons.vim.command,
        };
    }

    pub fn label(self: VimDisplayMode) []const u8 {
        return switch (self) {
            .normal => "NORMAL",
            .insert => "INSERT",
            .visual => "VISUAL",
            .visual_line => "V-LINE",
            .operator => "OPERATOR",
            .replace => "REPLACE",
            .command => "COMMAND",
        };
    }
};

pub fn resolveVimDisplay(st: vim.Status, search_open: bool) VimDisplayMode {
    if (search_open) return .command;
    return switch (st.mode) {
        .insert => .insert,
        .visual => .visual,
        .visual_line => .visual_line,
        .normal => if (st.op != null)
            .operator
        else if (st.pending_key == 'r')
            .replace
        else
            .normal,
    };
}

const VimBadge = struct {
    display: VimDisplayMode,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const accent: Color = switch (self.display) {
            .normal => c.primary,
            .insert => c.syntax.added,
            .visual, .visual_line => c.syntax.number,
            .operator => c.syntax.call,
            .replace => c.syntax.removed,
            .command => c.syntax.keyword,
        };
        const bg: Color = if (c.dark) Color.hex(0x1c1c1f) else Color.hex(0xffffff);
        const border: Color = if (c.dark) Color.rgba(1, 1, 1, 0.10) else Color.rgba(0, 0, 0, 0.09);
        const label_color: Color = if (c.dark) Color.hex(0xf4f4f6) else Color.hex(0x4b4a52);
        cx.render(ui.box(.{
            .height = 20,
            .corner_radius = 6,
            .direction = .row,
            .gap = 5,
            .background = bg,
            .border_width = .{ .all = 1 },
            .border_color = border,
            .padding = .{ .each = .{ .top = 0, .right = 7, .bottom = 0, .left = 6 } },
            .alignment = .{ .main = .center, .cross = .center },
        }, .{
            IconView{ .icon = self.display.icon(), .size = 13, .color = accent },
            ui.text(self.display.label(), .{ .size = 10, .color = label_color, .weight = .semibold, .mono = true }),
        }));
    }
};

const Right = struct {
    view: lsp.StatusView,
    enabled: bool = true,
    notice: []const u8 = "",

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const diag = self.view.diagnostics;
        var lsp_buf: [64]u8 = undefined;
        const lsp_label = formatLspLabel(&lsp_buf, self.view);
        const enabled = self.enabled;
        const beacon_color: Color = switch (self.view.status) {
            .ready => c.syntax.added,
            .starting => c.syntax.number,
            .err => c.syntax.removed,
            .off => c.muted.withAlpha(if (enabled) 0.65 else 0.45),
        };
        const label_color: Color = switch (self.view.status) {
            .ready, .starting => if (c.dark) Color.hex(0xf4f4f6) else Color.hex(0x4b4a52),
            .err => c.syntax.removed,
            .off => c.muted.withAlpha(if (enabled) 1.0 else 0.65),
        };
        const badge_bg: Color = if (c.dark) Color.hex(0x1c1c1f) else Color.hex(0xffffff);
        const badge_hover: Color = if (c.dark) Color.hex(0x27272c) else Color.hex(0xf4f4f6);
        const badge_border: Color = if (c.dark) Color.rgba(1, 1, 1, 0.10) else Color.rgba(0, 0, 0, 0.09);

        cx.render(ui.box(.{
            .direction = .row,
            .alignment = .{ .cross = .center },
            .gap = 8,
        }, .{
            ui.when(self.notice.len > 0, .{
                ui.text(self.notice, .{ .size = 11, .color = c.muted }),
                Separator{},
            }),
            ui.when(diag.hasIssues(), .{
                Diagnostics{ .summary = diag },
                Separator{},
            }),
            ui.when(self.view.has_file and self.view.language_display.len > 0, .{
                ui.text(self.view.language_display, .{ .size = 11, .color = c.muted, .weight = .medium }),
                Separator{},
            }),
            clickable.box(.{
                .fill = badge_bg,
                .hover = badge_hover,
                .on_click = cx.command(lsp_client.toggleCommand),
            }, .{
                .height = 20,
                .corner_radius = 6,
                .direction = .row,
                .gap = 5,
                .border_width = .{ .all = 1 },
                .border_color = badge_border,
                .padding = .{ .each = .{ .top = 0, .right = 7, .bottom = 0, .left = 6 } },
                .alignment = .{ .main = .center, .cross = .center },
                .cursor = .pointer,
            }, .{
                IconView{ .icon = icons.lsp, .size = 13, .color = beacon_color },
                ui.textFmt("{s}", .{lsp_label}, .{ .size = 10, .color = label_color, .weight = .semibold, .mono = true }),
            }),
        }));
    }
};

const Diagnostics = struct {
    summary: lsp.DiagnosticsSummary,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const hover_bg: Color = if (c.dark) Color.hex(0x242429) else Color.hex(0xebebee);
        cx.render(clickable.box(.{
            .fill = Color.transparent,
            .hover = hover_bg,
            .on_click = cx.command(problems.toggle),
        }, .{
            .height = 20,
            .corner_radius = 5,
            .direction = .row,
            .alignment = .{ .cross = .center },
            .padding = .{ .symmetric = .{ .x = 5, .y = 0 } },
            .gap = 6,
            .cursor = .pointer,
        }, .{
            ui.when(self.summary.errors > 0, .{
                ui.box(.{ .direction = .row, .alignment = .{ .cross = .center }, .gap = 3 }, .{
                    Svg{ .path = Lucide.circle_x, .size = 11, .no_fill = true, .stroke_color = c.syntax.removed, .stroke_width = 1.8 },
                    ui.textFmt("{d}", .{self.summary.errors}, .{ .size = 11, .color = c.syntax.removed, .weight = .medium, .mono = true }),
                }),
            }),
            ui.when(self.summary.warnings > 0, .{
                ui.box(.{ .direction = .row, .alignment = .{ .cross = .center }, .gap = 3 }, .{
                    IconView{ .icon = icons.problems, .size = 12, .color = c.syntax.number },
                    ui.textFmt("{d}", .{self.summary.warnings}, .{ .size = 11, .color = c.syntax.number, .weight = .medium, .mono = true }),
                }),
            }),
        }));
    }
};

const Separator = struct {
    pub fn render(_: @This(), cx: *Cx) void {
        cx.render(ui.box(.{ .width = 1, .height = 11, .background = theme.color.border }, .{}));
    }
};

test "cursorPos logical line, UTF-8 column, and selection count" {
    const empty = cursorPos("", 0, null);
    try std.testing.expectEqual(@as(usize, 1), empty.line);
    try std.testing.expectEqual(@as(usize, 1), empty.col);
    try std.testing.expectEqual(@as(usize, 0), empty.selected);

    const text = "fn main() {\n    héllo\n}";
    // Byte offset at 'l' after "hé" (line 2, col 7: 4 spaces + 'h' + 'é' -> next is col 7).
    const idx = std.mem.indexOf(u8, text, "llo").?;
    const pos = cursorPos(text, idx, null);
    try std.testing.expectEqual(@as(usize, 2), pos.line);
    try std.testing.expectEqual(@as(usize, 7), pos.col);

    // Selection across UTF-8 characters counts codepoints, not raw bytes.
    const h_idx = std.mem.indexOf(u8, text, "héllo").?;
    const sel = cursorPos(text, h_idx + "héllo".len, h_idx);
    try std.testing.expectEqual(@as(usize, 5), sel.selected);
}

test "footer LSP and Vim search formatting" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("zls", formatLspLabel(&buf, .{
        .status = .ready,
        .server_name = "zls",
        .language_id = "zig",
        .language_display = "Zig",
        .diagnostics = .{},
        .has_file = true,
    }));
    try std.testing.expectEqualStrings("zls", formatLspLabel(&buf, .{
        .status = .starting,
        .server_name = "zls",
        .language_id = "zig",
        .language_display = "Zig",
        .diagnostics = .{},
        .has_file = true,
    }));
    try std.testing.expectEqualStrings("LSP", formatLspLabel(&buf, .{
        .status = .off,
        .server_name = "",
        .language_id = "markdown",
        .language_display = "Markdown",
        .diagnostics = .{},
        .has_file = true,
    }));

    var sbuf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("/main", formatVimSearch(&sbuf, false, "main"));
    try std.testing.expectEqualStrings("?err", formatVimSearch(&sbuf, true, "err"));

    try std.testing.expectEqual(VimDisplayMode.normal, resolveVimDisplay(.{ .mode = .normal }, false));
    try std.testing.expectEqual(VimDisplayMode.insert, resolveVimDisplay(.{ .mode = .insert }, false));
    try std.testing.expectEqual(VimDisplayMode.visual, resolveVimDisplay(.{ .mode = .visual }, false));
    try std.testing.expectEqual(VimDisplayMode.visual_line, resolveVimDisplay(.{ .mode = .visual_line }, false));
    try std.testing.expectEqual(VimDisplayMode.operator, resolveVimDisplay(.{ .mode = .normal, .op = 'd' }, false));
    try std.testing.expectEqual(VimDisplayMode.replace, resolveVimDisplay(.{ .mode = .normal, .pending_key = 'r' }, false));
    try std.testing.expectEqual(VimDisplayMode.command, resolveVimDisplay(.{ .mode = .normal }, true));
}
