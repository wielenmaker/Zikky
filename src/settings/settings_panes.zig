//! What the settings page shows: panes of sections of rows, like Rex's.

const std = @import("std");
const gooey = @import("gooey");
const icons = @import("../ui/icons.zig");
const Switch = @import("settings.zig").Settings.Switch;
const shortcuts = @import("../shortcuts/shortcuts.zig");
const lsp = @import("../lsp/lsp.zig");

const Color = gooey.Color;

pub const Control = union(enum) { toggle: Switch, lsp_server: u8, font, font_weight, font_size, exclude, theme, preview, shortcut: shortcuts.Id };

pub const Row = struct { label: []const u8, control: Control };
/// An empty title shows the group alone; `requires` hides the section while that switch is off.
pub const Section = struct { title: []const u8, rows: []const Row, requires: ?Switch = null };

pub const Pane = struct {
    name: []const u8,
    icon: icons.Icon,
    tint: Color,
    sections: []const Section,

    /// The search field keeps panes whose name, row label, or LSP server name contains `q`.
    pub fn matches(self: *const Pane, q: []const u8) bool {
        if (contains(self.name, q)) return true;
        for (self.sections) |s| for (s.rows) |r| {
            if (contains(r.label, q)) return true;
            if (r.control == .lsp_server and contains(lsp.servers[r.control.lsp_server].name, q)) return true;
        };
        return false;
    }
};

fn contains(text: []const u8, q: []const u8) bool {
    var i: usize = 0;
    while (i + q.len <= text.len) : (i += 1) {
        if (std.ascii.startsWithIgnoreCase(text[i..], q)) return true;
    }
    return false;
}

pub const panes = [_]Pane{
    .{ .name = "Appearance", .icon = icons.theme, .tint = Color.hex(0xa855f7), .sections = &.{
        .{ .title = "Theme", .rows = &.{.{ .label = "Appearance", .control = .theme }} },
        // The preview's label isn't shown; it lets a search for a theme find the pane.
        .{ .title = "", .rows = &.{.{ .label = "Light Dark System", .control = .preview }} },
        .{ .title = "Text", .rows = &.{
            .{ .label = "Font", .control = .font },
            .{ .label = "Font weight", .control = .font_weight },
            .{ .label = "Font size", .control = .font_size },
        } },
    } },
    .{ .name = "Editor", .icon = icons.file_code, .tint = Color.hex(0x3b82f6), .sections = &.{
        .{ .title = "Editing", .rows = &.{
            .{ .label = "Vim mode", .control = .{ .toggle = .vim_mode } },
            .{ .label = "Wrap long lines", .control = .{ .toggle = .soft_wrap } },
            .{ .label = "Show line numbers", .control = .{ .toggle = .line_numbers } },
            .{ .label = "Smooth caret", .control = .{ .toggle = .smooth_caret } },
        } },
    } },
    .{ .name = "LSP", .icon = icons.lsp, .tint = Color.hex(0x0d9488), .sections = &.{
        .{ .title = "General", .rows = &.{
            .{ .label = "Enable language servers", .control = .{ .toggle = .lsp_enabled } },
        } },
        .{ .title = "Features", .requires = .lsp_enabled, .rows = &.{
            .{ .label = "Autocomplete while typing", .control = .{ .toggle = .lsp_autocomplete } },
            .{ .label = "Inline diagnostics", .control = .{ .toggle = .lsp_diagnostics } },
            .{ .label = "Active-line diagnostic pill", .control = .{ .toggle = .lsp_diagnostic_pill } },
            .{ .label = "Hover cards", .control = .{ .toggle = .lsp_hover } },
            .{ .label = "Format on save", .control = .{ .toggle = .lsp_format_on_save } },
        } },
        .{ .title = "Language Servers", .requires = .lsp_enabled, .rows = &lsp_server_rows },
    } },
    .{ .name = "Files", .icon = icons.folder_closed, .tint = Color.hex(0xf59e0b), .sections = &.{
        .{ .title = "File Tree", .rows = &.{
            .{ .label = "Show hidden files", .control = .{ .toggle = .show_hidden } },
            .{ .label = "Excluded folders", .control = .exclude },
        } },
    } },
    .{ .name = "Session", .icon = icons.tabs, .tint = Color.hex(0x22c55e), .sections = &.{
        .{ .title = "Startup", .rows = &.{
            .{ .label = "Reopen the last folder and file", .control = .{ .toggle = .restore_session } },
        } },
    } },
    .{ .name = "Keyboard", .icon = icons.command, .tint = Color.hex(0x64748b), .sections = &.{
        .{ .title = "Shortcuts", .rows = &shortcut_rows },
    } },
};

const lsp_server_rows = blk: {
    var rows: [lsp.servers.len]Row = undefined;
    for (&rows, lsp.servers, 0..) |*r, entry, i| {
        r.* = .{ .label = entry.languages, .control = .{ .lsp_server = @intCast(i) } };
    }
    break :blk rows;
};

const shortcut_rows = blk: {
    var rows: [shortcuts.all.values.len]Row = undefined;
    for (&rows, std.enums.values(shortcuts.Id)) |*r, id| r.* = .{ .label = shortcuts.all.get(id).title, .control = .{ .shortcut = id } };
    break :blk rows;
};

/// The pane to show: the selected one, or the first the search keeps.
pub fn shown(selected: u8, q: []const u8) u8 {
    if (panes[selected].matches(q)) return selected;
    for (panes, 0..) |p, i| if (p.matches(q)) return @intCast(i);
    return selected;
}

test "LSP pane matches feature labels and server binary names" {
    const lsp_pane = &panes[2];
    try std.testing.expectEqualStrings("LSP", lsp_pane.name);
    try std.testing.expectEqual(@as(?Switch, null), lsp_pane.sections[0].requires);
    try std.testing.expectEqual(@as(?Switch, .lsp_enabled), lsp_pane.sections[1].requires);
    try std.testing.expectEqual(@as(?Switch, .lsp_enabled), lsp_pane.sections[2].requires);
    try std.testing.expect(lsp_pane.matches("jdtls"));
    try std.testing.expect(lsp_pane.matches("clangd"));
    try std.testing.expect(lsp_pane.matches("Format on save"));
    try std.testing.expect(lsp_pane.matches("Hover"));
    try std.testing.expect(!lsp_pane.matches("vim mode"));
    try std.testing.expect(panes[0].matches("Font weight"));
}
