//! What the settings window's controls do: panes, switches, the excluded
//! folders and the appearance, each saved as it changes.

const std = @import("std");
const gooey = @import("gooey");
const store = @import("../store.zig");
const keys = @import("../keys.zig");
const appearance = @import("../appearance.zig");
const workspace = @import("../tree/workspace.zig");
const settings_panes = @import("settings_panes.zig");
const Settings = @import("settings.zig").Settings;
const AppState = @import("../state.zig").AppState;
const lsp = @import("../lsp/lsp.zig");
const lsp_client = @import("../lsp/client.zig");
const autocomplete = @import("../overlays/autocomplete.zig");
const lsp_ui = @import("../overlays/lsp_ui.zig");

pub fn selectPane(s: *AppState, _: *gooey.Window, pane: u8) void {
    s.settings_pane = pane;
    s.settings_query = "";
}

pub fn prevPane(s: *AppState, _: *gooey.Window) void {
    s.settings_pane -|= 1;
}

pub fn nextPane(s: *AppState, _: *gooey.Window) void {
    s.settings_pane = @min(s.settings_pane + 1, settings_panes.panes.len - 1);
}

pub fn flip(s: *AppState, _: *gooey.Window, sw: Settings.Switch) void {
    s.settings.flip(sw);
    save(s, s.main);
    switch (sw) {
        .vim_mode => applyVim(s, s.main),
        .show_hidden => workspace.reload(s, s.main),
        .lsp_enabled => lsp_client.applySettings(s, s.main),
        .lsp_autocomplete => if (!s.settings.lsp_autocomplete) {
            autocomplete.reset(&s.autocomplete);
            lsp_client.cancelCompletion();
        },
        .lsp_hover => if (!s.settings.lsp_hover and !s.lsp_ui.hover_from_keyboard) {
            lsp_ui.closeHover(&s.lsp_ui);
        },
        else => {},
    }
    s.main.requestRender();
}

pub fn toggleLspServer(s: *AppState, _: *gooey.Window, idx: u8) void {
    if (idx >= lsp.servers.len) return;
    _ = s.settings.toggleLspServer(s.arena, lsp.servers[idx].name);
    save(s, s.main);
    lsp_client.applySettings(s, s.main);
    s.main.requestRender();
}

pub fn applyExclude(s: *AppState, _: *gooey.Window) void {
    if (std.mem.eql(u8, s.exclude_edit, s.settings.exclude)) return;
    s.settings.exclude = s.arena.dupe(u8, s.exclude_edit) catch return;
    save(s, s.main);
    workspace.reload(s, s.main);
    s.main.requestRender();
}

pub fn setAppearance(s: *AppState, g: *gooey.Window, mode: Settings.Appearance) void {
    s.settings.appearance = mode;
    appearance.apply(mode);
    save(s, g);
    s.main.requestRender();
    g.requestRender();
}

pub fn save(s: *AppState, g: *gooey.Window) void {
    store.save(g.io, Settings.file, s.settings);
}

/// Keys and clicks go through `keys.capture` (quick open, the terminal,
/// the find bar, vim) before the focused widget.
pub fn applyVim(_: *AppState, g: *gooey.Window) void {
    g.key_capture = keys.capture;
}
