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

/// Formats the LSP status label for the right side of the footer.
pub fn formatLspLabel(buf: []u8, view: lsp.StatusView) []const u8 {
    const state = view.status.label();
    if (view.server_name.len > 0) {
        return std.fmt.bufPrint(buf, "{s} · {s}", .{ view.server_name, state }) catch view.server_name;
    }
    return std.fmt.bufPrint(buf, "LSP · {s}", .{state}) catch "LSP";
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

        cx.render(ui.box(.{
            .width = self.width,
            .height = theme.footer_height,
            .direction = .row,
            .alignment = .{ .main = .space_between, .cross = .center },
            .padding = .{ .each = .{
                .top = 0,
                .right = theme.inset + 6,
                .bottom = 0,
                .left = self.left + 6,
            } },
        }, .{
            Left{ .vim_enabled = s.settings.vim_mode, .vim_st = vim_st, .vim_search_open = s.find.open and s.find.vim, .vim_search_back = s.find.backward, .vim_search_query = s.find.query, .pos = pos },
            Right{ .view = lsp_view },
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

        cx.render(ui.box(.{
            .direction = .row,
            .alignment = .{ .cross = .center },
            .gap = 8,
        }, .{
            ui.when(self.vim_enabled, .{
                VimBadge{ .mode = self.vim_st.mode },
                ui.when(pending.len > 0, .{
                    ui.textFmt("{s}", .{pending}, .{ .size = 11, .color = c.foreground, .weight = .medium, .mono = true }),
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

const VimBadge = struct {
    mode: vim.Mode,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const accent: Color = switch (self.mode) {
            .normal => c.primary,
            .insert => c.syntax.added,
            .visual, .visual_line => c.syntax.number,
        };
        const bg_alpha: f32 = if (c.dark) 0.18 else 0.12;
        cx.render(ui.box(.{
            .height = 18,
            .corner_radius = 5,
            .background = accent.withAlpha(bg_alpha),
            .border_width = .{ .all = 1 },
            .border_color = accent.withAlpha(0.24),
            .padding = .{ .symmetric = .{ .x = 6, .y = 0 } },
            .alignment = .{ .main = .center, .cross = .center },
        }, .{
            ui.text(vim.modeLabel(self.mode), .{ .size = 10, .color = accent, .weight = .semibold, .mono = true }),
        }));
    }
};

const Right = struct {
    view: lsp.StatusView,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        const diag = self.view.diagnostics;
        var lsp_buf: [64]u8 = undefined;
        const lsp_label = formatLspLabel(&lsp_buf, self.view);
        const dot_color: Color = switch (self.view.status) {
            .ready => c.syntax.added,
            .starting => c.syntax.number,
            .err => c.syntax.removed,
            .off => c.muted.withAlpha(0.45),
        };
        const label_color: Color = switch (self.view.status) {
            .ready => c.foreground,
            .err => c.syntax.removed,
            .starting, .off => c.muted,
        };

        cx.render(ui.box(.{
            .direction = .row,
            .alignment = .{ .cross = .center },
            .gap = 8,
        }, .{
            ui.when(diag.hasIssues(), .{
                Diagnostics{ .summary = diag },
                Separator{},
            }),
            ui.box(.{
                .direction = .row,
                .alignment = .{ .cross = .center },
                .gap = 5,
            }, .{
                ui.box(.{ .width = 6, .height = 6, .corner_radius = 3, .background = dot_color }, .{}),
                ui.textFmt("{s}", .{lsp_label}, .{ .size = 11, .color = label_color, .weight = .medium }),
            }),
            ui.when(self.view.has_file and self.view.language_display.len > 0, .{
                Separator{},
                ui.text(self.view.language_display, .{ .size = 11, .color = c.muted, .weight = .medium }),
            }),
        }));
    }
};

const Diagnostics = struct {
    summary: lsp.DiagnosticsSummary,

    pub fn render(self: @This(), cx: *Cx) void {
        const c = theme.color;
        cx.render(ui.box(.{
            .direction = .row,
            .alignment = .{ .cross = .center },
            .gap = 6,
        }, .{
            ui.when(self.summary.errors > 0, .{
                ui.box(.{ .direction = .row, .alignment = .{ .cross = .center }, .gap = 3 }, .{
                    Svg{ .path = Lucide.circle_x, .size = 11, .no_fill = true, .stroke_color = c.syntax.removed, .stroke_width = 1.8 },
                    ui.textFmt("{d}", .{self.summary.errors}, .{ .size = 11, .color = c.syntax.removed, .weight = .medium, .mono = true }),
                }),
            }),
            ui.when(self.summary.warnings > 0, .{
                ui.box(.{ .direction = .row, .alignment = .{ .cross = .center }, .gap = 3 }, .{
                    Svg{ .path = Lucide.triangle_alert, .size = 11, .no_fill = true, .stroke_color = c.syntax.number, .stroke_width = 1.8 },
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
    try std.testing.expectEqualStrings("zls · Ready", formatLspLabel(&buf, .{
        .status = .ready,
        .server_name = "zls",
        .language_id = "zig",
        .language_display = "Zig",
        .diagnostics = .{},
        .has_file = true,
    }));
    try std.testing.expectEqualStrings("zls · Starting", formatLspLabel(&buf, .{
        .status = .starting,
        .server_name = "zls",
        .language_id = "zig",
        .language_display = "Zig",
        .diagnostics = .{},
        .has_file = true,
    }));
    try std.testing.expectEqualStrings("LSP · Off", formatLspLabel(&buf, .{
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
}
