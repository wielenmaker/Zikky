//! User settings, kept in settings.json and changed from the settings page (⌘,).

const std = @import("std");

pub const Settings = struct {
    /// An `editor_font.families` name.
    font: []const u8 = "JetBrains Mono Nerd Font",
    font_weight: FontWeight = .regular,
    font_size: f32 = 13,
    appearance: Appearance = .system,
    vim_mode: bool = true,
    soft_wrap: bool = true,
    line_numbers: bool = true,
    smooth_caret: bool = true,
    show_hidden: bool = false,
    /// Comma-separated folder names the tree skips.
    exclude: []const u8 = ".git, .zig-cache, node_modules, target, zig-out, zig-pkg",
    restore_session: bool = false,
    /// Master LSP switch (persisted and synced with the footer LSP toggle).
    lsp_enabled: bool = true,
    /// Auto-popup completion while typing (manual Ctrl+Space still works).
    lsp_autocomplete: bool = true,
    /// Inline wavy underlines and gutter severity dots.
    lsp_diagnostics: bool = true,
    /// Bottom-right active-line diagnostic banner.
    lsp_diagnostic_pill: bool = true,
    /// Mouse-dwell hover cards and diagnostic tooltips.
    lsp_hover: bool = true,
    /// Request LSP document formatting before saving on ⌘S.
    lsp_format_on_save: bool = false,
    /// Language server names individually disabled in Settings › LSP (e.g. "jdtls").
    lsp_disabled_servers: []const []const u8 = &.{},
    /// Shortcuts changed from their defaults (Settings › Keyboard).
    shortcuts: []const Shortcut = &.{},

    pub const file = "settings.json";

    /// A `shortcuts.Id` name and its keys ("cmd-shift-o"); "" for none.
    pub const Shortcut = struct { id: []const u8, keys: []const u8 };

    pub const Appearance = enum { system, light, dark };

    pub const FontWeight = enum {
        thin,
        extra_light,
        light,
        regular,
        medium,
        semibold,
        bold,
        extra_bold,
    };

    /// The settings shown as toggles.
    pub const Switch = enum {
        vim_mode,
        soft_wrap,
        line_numbers,
        smooth_caret,
        show_hidden,
        restore_session,
        lsp_enabled,
        lsp_autocomplete,
        lsp_diagnostics,
        lsp_diagnostic_pill,
        lsp_hover,
        lsp_format_on_save,
    };

    pub fn get(self: *const Settings, sw: Switch) bool {
        return switch (sw) {
            inline else => |t| @field(self, @tagName(t)),
        };
    }

    pub fn flip(self: *Settings, sw: Switch) void {
        switch (sw) {
            inline else => |t| @field(self, @tagName(t)) = !@field(self, @tagName(t)),
        }
    }

    pub fn lspServerEnabled(self: *const Settings, server_name: []const u8) bool {
        if (server_name.len == 0) return true;
        for (self.lsp_disabled_servers) |name| {
            if (std.mem.eql(u8, name, server_name)) return false;
        }
        return true;
    }

    pub fn setLspServerEnabled(self: *Settings, arena: std.mem.Allocator, server_name: []const u8, enabled: bool) void {
        if (server_name.len == 0) return;
        const already_enabled = self.lspServerEnabled(server_name);
        if (already_enabled == enabled) return;

        const old = self.lsp_disabled_servers;
        const list = arena.alloc([]const u8, old.len + 1) catch return;
        var n: usize = 0;
        for (old) |name| {
            if (!std.mem.eql(u8, name, server_name)) {
                list[n] = name;
                n += 1;
            }
        }
        if (!enabled) {
            list[n] = arena.dupe(u8, server_name) catch return;
            n += 1;
        }
        self.lsp_disabled_servers = list[0..n];
    }

    pub fn toggleLspServer(self: *Settings, arena: std.mem.Allocator, server_name: []const u8) bool {
        const next = !self.lspServerEnabled(server_name);
        self.setLspServerEnabled(arena, server_name, next);
        return next;
    }

    pub fn excludes(self: *const Settings, name: []const u8) bool {
        var it = std.mem.tokenizeScalar(u8, self.exclude, ',');
        while (it.next()) |n| if (std.mem.eql(u8, std.mem.trim(u8, n, " "), name)) return true;
        return false;
    }
};

test "excludes" {
    const s = Settings{};
    try std.testing.expect(s.excludes("zig-out"));
    try std.testing.expect(!s.excludes("src"));
}

test "fine-grained LSP defaults, per-server toggles, and JSON round-trip" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var s = Settings{};
    try std.testing.expect(s.get(.lsp_enabled));
    try std.testing.expect(s.get(.lsp_autocomplete));
    try std.testing.expect(s.get(.lsp_diagnostics));
    try std.testing.expect(s.get(.lsp_diagnostic_pill));
    try std.testing.expect(s.get(.lsp_hover));
    try std.testing.expect(!s.get(.lsp_format_on_save));
    try std.testing.expect(s.lspServerEnabled("jdtls"));
    try std.testing.expect(s.lspServerEnabled("zls"));

    s.flip(.lsp_format_on_save);
    s.flip(.lsp_diagnostic_pill);
    try std.testing.expect(s.lsp_format_on_save);
    try std.testing.expect(!s.lsp_diagnostic_pill);

    try std.testing.expect(!s.toggleLspServer(arena, "jdtls"));
    try std.testing.expect(!s.lspServerEnabled("jdtls"));
    try std.testing.expect(s.lspServerEnabled("zls"));
    try std.testing.expect(!s.toggleLspServer(arena, "clangd"));
    try std.testing.expectEqual(@as(usize, 2), s.lsp_disabled_servers.len);

    // Re-enabling removes only that server.
    try std.testing.expect(s.toggleLspServer(arena, "jdtls"));
    try std.testing.expect(s.lspServerEnabled("jdtls"));
    try std.testing.expect(!s.lspServerEnabled("clangd"));
    try std.testing.expectEqual(@as(usize, 1), s.lsp_disabled_servers.len);

    // JSON round-trip preserves all LSP settings and disabled servers list.
    const json = try std.json.Stringify.valueAlloc(arena, s, .{ .whitespace = .indent_2 });
    const parsed = try std.json.parseFromSliceLeaky(Settings, arena, json, .{ .ignore_unknown_fields = true });
    try std.testing.expectEqual(s.lsp_enabled, parsed.lsp_enabled);
    try std.testing.expectEqual(s.lsp_autocomplete, parsed.lsp_autocomplete);
    try std.testing.expectEqual(s.lsp_diagnostics, parsed.lsp_diagnostics);
    try std.testing.expectEqual(s.lsp_diagnostic_pill, parsed.lsp_diagnostic_pill);
    try std.testing.expectEqual(s.lsp_hover, parsed.lsp_hover);
    try std.testing.expectEqual(s.lsp_format_on_save, parsed.lsp_format_on_save);
    try std.testing.expect(parsed.lspServerEnabled("jdtls"));
    try std.testing.expect(!parsed.lspServerEnabled("clangd"));

    // Legacy settings.json without LSP or font_weight keys loads cleanly with defaults.
    const legacy = try std.json.parseFromSliceLeaky(Settings, arena, "{\"vim_mode\":false}", .{ .ignore_unknown_fields = true });
    try std.testing.expect(!legacy.vim_mode);
    try std.testing.expectEqual(Settings.FontWeight.regular, legacy.font_weight);
    try std.testing.expect(legacy.lsp_enabled);
    try std.testing.expect(!legacy.lsp_format_on_save);
    try std.testing.expect(legacy.lspServerEnabled("jdtls"));

    // Font weight round-trips through JSON.
    s.font_weight = .light;
    const fw_json = try std.json.Stringify.valueAlloc(arena, s, .{ .whitespace = .indent_2 });
    const fw_parsed = try std.json.parseFromSliceLeaky(Settings, arena, fw_json, .{ .ignore_unknown_fields = true });
    try std.testing.expectEqual(Settings.FontWeight.light, fw_parsed.font_weight);
}
