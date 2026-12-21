//! Interactive LSP feature controller:
//! - Mouse hover (immediate diagnostic tooltip + 350ms dwell symbol hover) & keyboard hover (`K`)
//! - Go to Definition (`F12`, `⌘+Click`, Vim `gd`) + Navigation Back stack (`Ctrl+-`)
//! - Find References (`Shift+F12`, Vim `gr`) with live line previews
//! - Format Document (`Shift+Alt+F`) preserving undo, cursor, and scroll
//! - Rename Symbol (`F2`) with inline popover and multi-file WorkspaceEdit application
//! - Code Actions / Quick Fixes (`⌘.`) with WorkspaceEdit application
//! - Next / Previous Diagnostic (`F8` / `Shift+F8`, Vim `]d` / `[d`)

const std = @import("std");
const builtin = @import("builtin");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const lsp = @import("../lsp/lsp.zig");
const protocol = @import("../lsp/protocol.zig");
const features = @import("../lsp/features.zig");
const lsp_client = @import("../lsp/client.zig");
const tabs = @import("../editor/tabs.zig");
const tab_actions = @import("../editor/tab_actions.zig");
const save = @import("../editor/save.zig");
const session = @import("../session.zig");
const autocomplete = @import("autocomplete.zig");
const problems = @import("problems.zig");

const CodeEditorState = gooey.widgets.CodeEditorState;
const TextSystem = gooey.text.TextSystem;
const alloc = std.heap.smp_allocator;

pub const rename_input_id = "lsp-rename-input";
pub const loc_row_height: f32 = 34;
pub const loc_row_gap: f32 = 2;
pub const loc_max_visible: u32 = 8;
pub const action_row_height: f32 = 28;
pub const action_row_gap: f32 = 2;
pub const action_max_visible: u32 = 8;

const hover_dwell_ms: i64 = 350;
const hover_dismiss_grace_ms: i64 = 200;
const notice_duration_ms: i64 = 2200;
const format_on_save_timeout_ms: i64 = 1500;
const max_nav_history: usize = 32;

pub const LocationsKind = enum {
    definitions,
    references,

    pub fn title(self: LocationsKind) []const u8 {
        return switch (self) {
            .definitions => "Definitions",
            .references => "References",
        };
    }
};

pub const NavEntry = struct {
    path_buf: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    pos: protocol.Position = .{},

    pub fn path(self: *const NavEntry) []const u8 {
        return self.path_buf[0..self.path_len];
    }
};

pub const LocationPreview = struct {
    text_buf: [120]u8 = undefined,
    text_len: usize = 0,

    pub fn text(self: *const LocationPreview) []const u8 {
        return self.text_buf[0..self.text_len];
    }
};

pub const LspUi = struct {
    // --- Hover (diagnostic + LSP textDocument/hover) ---
    hover_open: bool = false,
    hover_anchor_x: f32 = 0,
    hover_anchor_end_x: f32 = 0,
    hover_anchor_top_y: f32 = 0,
    hover_anchor_bottom_y: f32 = 0,
    hover_card_id: u32 = 0,
    hover_rect: autocomplete.Rect = .{},
    hover_has_diag: bool = false,
    hover_has_doc: bool = false,
    hover_from_keyboard: bool = false,
    hover_leave_ms: i64 = 0,
    hover_pending_id: ?u64 = null,
    hover_req_token_start: usize = std.math.maxInt(usize),
    hover_req_editor: usize = 0,

    // Mouse dwell tracking
    mouse_in_editor: bool = false,
    mouse_x: f32 = 0,
    mouse_y: f32 = 0,
    mouse_move_ms: i64 = 0,
    mouse_token_start: usize = std.math.maxInt(usize),
    mouse_hover_sent_token: usize = std.math.maxInt(usize),

    // --- Locations popover (Definitions / References) ---
    locations_open: bool = false,
    locations_kind: LocationsKind = .references,
    locations_selected: u32 = 0,
    locations_kbd: bool = false,
    locations_list: gooey.widgets.UniformListState = gooey.widgets.UniformListState.initWithGap(0, loc_row_height, loc_row_gap),
    locations_rect: autocomplete.Rect = .{},

    // --- Code Actions popover ---
    actions_open: bool = false,
    actions_selected: u32 = 0,
    actions_kbd: bool = false,
    actions_list: gooey.widgets.UniformListState = gooey.widgets.UniformListState.initWithGap(0, action_row_height, action_row_gap),
    actions_rect: autocomplete.Rect = .{},
    actions_anchor_x: f32 = 0,
    actions_anchor_top_y: f32 = 0,
    actions_anchor_bottom_y: f32 = 0,

    // --- Rename inline popover ---
    rename_open: bool = false,
    rename_focus: bool = false,
    rename_query: []const u8 = "",
    rename_pos: protocol.Position = .{},
    rename_rect: autocomplete.Rect = .{},
    rename_anchor_x: f32 = 0,
    rename_anchor_top_y: f32 = 0,
    rename_anchor_bottom_y: f32 = 0,

    // --- Pending request IDs ---
    def_pending_id: ?u64 = null,
    refs_pending_id: ?u64 = null,
    format_pending_id: ?u64 = null,
    format_editor: usize = 0,
    format_revision: u64 = 0,
    format_then_save: bool = false,
    format_save_node: u32 = tabs.untitled,
    format_save_deadline_ms: i64 = 0,
    rename_pending_id: ?u64 = null,
    actions_pending_id: ?u64 = null,

    // --- Transient footer status notice ---
    notice_buf: [64]u8 = undefined,
    notice_len: usize = 0,
    notice_until_ms: i64 = 0,

    // --- Observed editor revision (dismiss hover on edit) ---
    seen_editor: usize = 0,
    seen_revision: u64 = 0,

    pub fn notice(self: *const LspUi) []const u8 {
        return self.notice_buf[0..self.notice_len];
    }

    pub fn hasModalPopover(self: *const LspUi) bool {
        return self.locations_open or self.actions_open or self.rename_open;
    }
};

// Module-static large backing buffers keep `AppState` tiny for stack-allocated tests.
var hover_diag: protocol.Diagnostic = .{};
var hover_info: features.HoverInfo = .{};
var locations_data: features.LocationList = .{};
var location_previews: [features.max_locations]LocationPreview = undefined;
var code_actions: []features.CodeActionItem = &.{};
var rename_seed_buf: [128]u8 = undefined;
var nav_history: [max_nav_history]NavEntry = undefined;
var nav_count: usize = 0;

pub fn hoverDiagnostic() *const protocol.Diagnostic {
    return &hover_diag;
}

pub fn hoverDoc() []const u8 {
    return hover_info.text();
}

pub fn locationsSlice() []const features.Location {
    return locations_data.slice();
}

pub fn locationPreview(i: usize) []const u8 {
    return if (i < locations_data.count) location_previews[i].text() else "";
}

pub fn codeActionsSlice() []const features.CodeActionItem {
    return code_actions;
}

pub fn setNotice(s: *AppState, g: *gooey.Window, msg: []const u8) void {
    const u = &s.lsp_ui;
    const n = @min(msg.len, u.notice_buf.len);
    @memcpy(u.notice_buf[0..n], msg[0..n]);
    u.notice_len = n;
    u.notice_until_ms = nowMs(g.io) + notice_duration_ms;
    g.requestRenderAfter(@intCast(notice_duration_ms + 50));
    g.requestRender();
}

pub fn closeHover(u: *LspUi) void {
    u.hover_open = false;
    u.hover_has_diag = false;
    u.hover_has_doc = false;
    u.hover_from_keyboard = false;
    u.hover_leave_ms = 0;
    u.hover_card_id = 0;
    u.hover_rect = .{};
    u.hover_pending_id = null;
    hover_info.text_len = 0;
    lsp_client.cancelRequest(.hover);
}

pub fn closeLocations(s: *AppState, g: *gooey.Window) void {
    s.lsp_ui.locations_open = false;
    s.lsp_ui.locations_kbd = false;
    s.lsp_ui.locations_rect = .{};
    s.tabs.focus = true;
    g.requestRender();
}

pub fn closeCodeActions(s: *AppState, g: *gooey.Window) void {
    s.lsp_ui.actions_open = false;
    s.lsp_ui.actions_kbd = false;
    s.lsp_ui.actions_rect = .{};
    freeStoredActions();
    s.tabs.focus = true;
    g.requestRender();
}

pub fn closeRename(s: *AppState, g: *gooey.Window) void {
    s.lsp_ui.rename_open = false;
    s.lsp_ui.rename_focus = false;
    s.lsp_ui.rename_rect = .{};
    s.tabs.focus = true;
    g.requestRender();
}

pub fn closeAll(s: *AppState) void {
    const u = &s.lsp_ui;
    closeHover(u);
    u.locations_open = false;
    u.locations_rect = .{};
    u.actions_open = false;
    u.actions_rect = .{};
    freeStoredActions();
    u.rename_open = false;
    u.rename_focus = false;
    u.rename_rect = .{};
    u.def_pending_id = null;
    u.refs_pending_id = null;
    u.format_pending_id = null;
    u.format_then_save = false;
    u.format_save_node = tabs.untitled;
    u.format_save_deadline_ms = 0;
    u.rename_pending_id = null;
    u.actions_pending_id = null;
}

fn freeStoredActions() void {
    if (code_actions.len > 0) {
        features.freeCodeActions(alloc, code_actions);
        code_actions = &.{};
    }
}

// =============================================================================
// Public commands (Command Palette, Shortcuts, Vim)
// =============================================================================

/// Keyboard hover (`K` in Vim normal mode, or `"LSP: Show Hover"`).
pub fn showHoverCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const pos = protocol.byteOffsetToPosition(text, cur);
    const anchor = cursorAnchor(ce, g.resources.text_system, cur);

    const u = &s.lsp_ui;
    closeHover(u);
    u.hover_anchor_x = anchor.x;
    u.hover_anchor_top_y = anchor.top_y;
    u.hover_anchor_bottom_y = anchor.bottom_y;
    u.hover_from_keyboard = true;
    u.hover_req_editor = @intFromPtr(ce);
    u.hover_req_token_start = autocomplete.identifierStart(text, cur);

    if (s.lsp.activeDiagnosticAtLine(pos.line)) |d| {
        hover_diag = d.*;
        u.hover_has_diag = true;
        u.hover_open = true;
    }

    if (s.lsp.status == .ready and s.lsp.capabilities.hover) {
        const path = s.lsp.activePath();
        if (lsp_client.requestHover(s, path, text, ta.revision, pos)) |id| {
            u.hover_pending_id = id;
        }
    } else if (!u.hover_has_diag) {
        setNotice(s, g, if (s.lsp.status != .ready) "LSP not ready" else "Hover not supported");
    }
    g.requestRender();
}

/// Go to Definition (`F12`, `⌘+Click`, Vim `gd`, `"LSP: Go to Definition"`).
pub fn gotoDefinitionCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    requestDefinitionAt(s, g, ce, @min(ce.text_area.cursor_byte, ce.text_area.getText().len));
}

fn requestDefinitionAt(s: *AppState, g: *gooey.Window, ce: *CodeEditorState, byte_off: usize) void {
    if (s.lsp.status != .ready or !s.lsp.capabilities.definition) {
        setNotice(s, g, if (s.lsp.status != .ready) "LSP not ready" else "Definition not supported");
        return;
    }
    const ta = &ce.text_area;
    const text = ta.getText();
    const pos = protocol.byteOffsetToPosition(text, @min(byte_off, text.len));
    const path = s.lsp.activePath();
    if (lsp_client.requestDefinition(s, path, text, ta.revision, pos)) |id| {
        s.lsp_ui.def_pending_id = id;
        closeHover(&s.lsp_ui);
    }
}

/// Find References (`Shift+F12`, Vim `gr`, `"LSP: Find References"`).
pub fn findReferencesCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (s.lsp.status != .ready or !s.lsp.capabilities.references) {
        setNotice(s, g, if (s.lsp.status != .ready) "LSP not ready" else "References not supported");
        return;
    }
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const pos = protocol.byteOffsetToPosition(text, cur);
    const path = s.lsp.activePath();
    if (lsp_client.requestReferences(s, path, text, ta.revision, pos)) |id| {
        s.lsp_ui.refs_pending_id = id;
        closeHover(&s.lsp_ui);
    }
}

/// Format Document (`Shift+Alt+F`, `"LSP: Format Document"`).
pub fn formatDocumentCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (s.lsp.status != .ready or !s.lsp.capabilities.formatting) {
        setNotice(s, g, if (s.lsp.status != .ready) "LSP not ready" else "Formatting not supported");
        return;
    }
    const ta = &ce.text_area;
    const path = s.lsp.activePath();
    if (lsp_client.requestFormatting(s, path, ta.getText(), ta.revision, ce.tab_size, !ce.use_hard_tabs)) |id| {
        s.lsp_ui.format_pending_id = id;
        s.lsp_ui.format_editor = @intFromPtr(ce);
        s.lsp_ui.format_revision = ta.revision;
        s.lsp_ui.format_then_save = false;
        s.lsp_ui.format_save_node = tabs.untitled;
        s.lsp_ui.format_save_deadline_ms = 0;
    }
}

/// Starts an async LSP format request before writing `t` to disk on `⌘S`.
/// Returns `false` if formatting isn't ready/supported (or already pending so a second `⌘S` saves immediately).
pub fn beginFormatOnSave(s: *AppState, g: *gooey.Window, t: *tabs.Tab) bool {
    const u = &s.lsp_ui;
    if (u.format_then_save) {
        u.format_pending_id = null;
        u.format_then_save = false;
        u.format_save_node = tabs.untitled;
        u.format_save_deadline_ms = 0;
        lsp_client.cancelRequest(.formatting);
        return false;
    }
    if (t.node == tabs.untitled or t.node >= s.tree.node_count or t.pending != null or t.placeholder.len > 0) return false;
    if (!s.settings.lsp_enabled or s.lsp.status != .ready or !s.lsp.capabilities.formatting) return false;
    const ce = tabs.editor(g, t.id()) orelse return false;
    const ta = &ce.text_area;
    const path = s.paths[t.node];
    const id = lsp_client.requestFormatting(s, path, ta.getText(), ta.revision, ce.tab_size, !ce.use_hard_tabs) orelse return false;
    u.format_pending_id = id;
    u.format_editor = @intFromPtr(ce);
    u.format_revision = ta.revision;
    u.format_then_save = true;
    u.format_save_node = t.node;
    u.format_save_deadline_ms = nowMs(g.io) + format_on_save_timeout_ms;
    g.requestRenderAfter(@intCast(format_on_save_timeout_ms + 20));
    return true;
}

fn finishFormatOnSave(s: *AppState, g: *gooey.Window, formatted: bool) void {
    const u = &s.lsp_ui;
    const node = u.format_save_node;
    u.format_then_save = false;
    u.format_save_node = tabs.untitled;
    u.format_save_deadline_ms = 0;
    for (s.tabs.items()) |*t| {
        if (t.node == node) {
            if (save.writeRealTab(s, g, t) and formatted) {
                setNotice(s, g, "Formatted & saved");
            }
            return;
        }
    }
}

/// Rename Symbol (`F2`, `"LSP: Rename Symbol…"`).
pub fn renameSymbolCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (s.lsp.status != .ready or !s.lsp.capabilities.rename) {
        setNotice(s, g, if (s.lsp.status != .ready) "LSP not ready" else "Rename not supported");
        return;
    }
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const span = identifierSpan(text, cur);
    if (span.end <= span.start) {
        setNotice(s, g, "No symbol under cursor");
        return;
    }

    const sym = text[span.start..span.end];
    const n = @min(sym.len, rename_seed_buf.len);
    @memcpy(rename_seed_buf[0..n], sym[0..n]);

    const anchor = cursorAnchor(ce, g.resources.text_system, span.start);
    const u = &s.lsp_ui;
    closeHover(u);
    autocomplete.reset(&s.autocomplete);
    u.locations_open = false;
    u.actions_open = false;
    u.rename_open = true;
    u.rename_focus = true;
    u.rename_query = rename_seed_buf[0..n];
    u.rename_pos = protocol.byteOffsetToPosition(text, cur);
    u.rename_anchor_x = anchor.x;
    u.rename_anchor_top_y = anchor.top_y;
    u.rename_anchor_bottom_y = anchor.bottom_y;
    s.tabs.focus = false;
    g.requestRender();
}

pub fn submitRename(s: *AppState, g: *gooey.Window) void {
    const u = &s.lsp_ui;
    if (!u.rename_open) return;
    const new_name = std.mem.trim(u8, u.rename_query, " \t\r\n");
    const pos = u.rename_pos;
    closeRename(s, g);
    if (new_name.len == 0) return;

    const ce = s.editor(g) orelse return;
    const ta = &ce.text_area;
    const path = s.lsp.activePath();
    if (lsp_client.requestRename(s, path, ta.getText(), ta.revision, pos, new_name)) |id| {
        u.rename_pending_id = id;
    }
}

/// Code Actions / Quick Fix (`⌘.`, `"LSP: Code Actions / Quick Fix"`).
pub fn codeActionsCommand(s: *AppState, g: *gooey.Window) void {
    const ce = s.editor(g) orelse return;
    if (s.lsp.status != .ready or !s.lsp.capabilities.code_action) {
        setNotice(s, g, if (s.lsp.status != .ready) "LSP not ready" else "Code actions not supported");
        return;
    }
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur = @min(ta.cursor_byte, text.len);
    const pos = protocol.byteOffsetToPosition(text, cur);
    const diag = s.lsp.activeDiagnosticAtLine(pos.line);
    const range: protocol.Range = if (diag) |d| .{
        .start = .{ .line = d.line, .character = d.character },
        .end = .{ .line = d.end_line, .character = d.end_character },
    } else .{
        .start = pos,
        .end = pos,
    };

    const anchor = cursorAnchor(ce, g.resources.text_system, cur);
    const u = &s.lsp_ui;
    u.actions_anchor_x = anchor.x;
    u.actions_anchor_top_y = anchor.top_y;
    u.actions_anchor_bottom_y = anchor.bottom_y;

    const path = s.lsp.activePath();
    if (lsp_client.requestCodeAction(s, path, text, ta.revision, range, diag)) |id| {
        u.actions_pending_id = id;
        closeHover(u);
    }
}

/// Triggered by clicking "Quick Fix" inside the diagnostic hover card: requests code actions
/// specifically for the hovered diagnostic (even if the text cursor is on another line).
pub fn codeActionsForHover(s: *AppState, g: *gooey.Window) void {
    const u = &s.lsp_ui;
    if (!u.hover_has_diag) return codeActionsCommand(s, g);
    const ce = s.editor(g) orelse return;
    if (s.lsp.status != .ready or !s.lsp.capabilities.code_action) return;

    const d = hover_diag;
    const range = protocol.Range{
        .start = .{ .line = d.line, .character = d.character },
        .end = .{ .line = d.end_line, .character = d.end_character },
    };
    u.actions_anchor_x = u.hover_anchor_x;
    u.actions_anchor_top_y = u.hover_anchor_top_y;
    u.actions_anchor_bottom_y = u.hover_anchor_bottom_y;

    const ta = &ce.text_area;
    const path = s.lsp.activePath();
    if (lsp_client.requestCodeAction(s, path, ta.getText(), ta.revision, range, &d)) |id| {
        u.actions_pending_id = id;
        closeHover(u);
        g.requestRender();
    }
}

/// Jump to next diagnostic in active file (`F8`, Vim `]d`).
pub fn nextDiagnosticCommand(s: *AppState, g: *gooey.Window) void {
    stepDiagnostic(s, g, 1);
}

/// Jump to previous diagnostic in active file (`Shift+F8`, Vim `[d`).
pub fn prevDiagnosticCommand(s: *AppState, g: *gooey.Window) void {
    stepDiagnostic(s, g, -1);
}

pub fn stepDiagnostic(s: *AppState, g: *gooey.Window, dir: i2) void {
    const diags = s.lsp.activeDiagnosticsList();
    if (diags.len == 0) {
        setNotice(s, g, "No diagnostics");
        return;
    }
    const ce = s.editor(g) orelse return;
    const ta = &ce.text_area;
    const text = ta.getText();
    const cur_pos = protocol.byteOffsetToPosition(text, @min(ta.cursor_byte, text.len));

    const idx = findDiagnosticStep(diags, cur_pos, dir);
    const d = &diags[idx];
    const target_byte = protocol.positionToByteOffset(text, .{ .line = d.line, .character = d.character });
    jumpInEditor(ce, target_byte);
    closeHover(&s.lsp_ui);
    g.requestRender();
}

/// Navigate back to the previous jump location (`Ctrl+-`, `"LSP: Navigate Back"`).
pub fn navigateBackCommand(s: *AppState, g: *gooey.Window) void {
    if (nav_count == 0) {
        setNotice(s, g, "Navigation stack empty");
        return;
    }
    nav_count -= 1;
    const entry = nav_history[nav_count];
    jumpToPathPosition(s, g, entry.path(), entry.pos, false);
    g.requestRender();
}

pub fn pickLocation(s: *AppState, g: *gooey.Window, index: u32) void {
    if (index >= locations_data.count) {
        closeLocations(s, g);
        return;
    }
    const loc = locations_data.items[index];
    closeLocations(s, g);
    jumpToUriPosition(s, g, loc.uri(), loc.range.start, true);
}

pub fn pickCodeAction(s: *AppState, g: *gooey.Window, index: u32) void {
    if (index >= code_actions.len) {
        closeCodeActions(s, g);
        return;
    }
    // Apply before freeing stored actions.
    const edit = &code_actions[index].edit;
    const touched = applyWorkspaceEdit(s, g, edit);
    closeCodeActions(s, g);
    if (touched > 0) {
        var buf: [64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Applied fix ({d} file{s})", .{ touched, if (touched == 1) "" else "s" }) catch "Applied fix";
        setNotice(s, g, msg);
    }
}

// =============================================================================
// Per-frame sync (drains responses, dwell timer, notice expiry)
// =============================================================================

pub fn sync(s: *AppState, g: *gooey.Window) void {
    const u = &s.lsp_ui;
    const now = nowMs(g.io);

    // Expire transient status notice (re-arm timer if another frame rendered early).
    if (u.notice_len > 0) {
        if (now >= u.notice_until_ms) {
            u.notice_len = 0;
        } else {
            const rem: u32 = @intCast(@min(u.notice_until_ms - now + 10, 5000));
            g.requestRenderAfter(rem);
        }
    }

    if (s.picker.open or s.palette.open or s.find.open or s.autocomplete.open) {
        if (u.hover_open) closeHover(u);
    }

    if (s.lsp.status != .ready) {
        if (u.format_then_save) {
            u.format_pending_id = null;
            lsp_client.cancelRequest(.formatting);
            finishFormatOnSave(s, g, false);
        }
        if (u.hover_open) closeHover(u);
        if (u.locations_open) u.locations_open = false;
        if (u.actions_open) {
            u.actions_open = false;
            freeStoredActions();
        }
        if (u.rename_open) u.rename_open = false;
    } else if (u.hover_has_diag and s.lsp.activeDiagnosticsList().len == 0) {
        u.hover_has_diag = false;
        if (!u.hover_has_doc) closeHover(u);
    }

    // Dismiss hover if active editor buffer changed or switched tabs.
    if (s.editor(g)) |ce| {
        const ptr = @intFromPtr(ce);
        if (ptr != u.seen_editor or ce.text_area.revision != u.seen_revision) {
            u.seen_editor = ptr;
            u.seen_revision = ce.text_area.revision;
            if (u.hover_open) closeHover(u);
            u.mouse_hover_sent_token = std.math.maxInt(usize);
        }
    }

    // 1. Drain hover response.
    if (lsp_client.takeResponse(.hover)) |resp| {
        var owned = resp;
        defer owned.deinit();
        if (u.hover_pending_id) |want| if (owned.request_id == want) {
            u.hover_pending_id = null;
            const ok = features.parseHoverInto(alloc, owned.json, &hover_info) catch false;
            if (ok and hover_info.text_len > 0) {
                u.hover_has_doc = true;
                u.hover_open = true;
                g.requestRender();
            } else if (u.hover_from_keyboard and !u.hover_has_diag) {
                setNotice(s, g, "No hover info");
            }
        };
    }

    // 2. Drain definition response.
    if (lsp_client.takeResponse(.definition)) |resp| {
        var owned = resp;
        defer owned.deinit();
        if (u.def_pending_id) |want| if (owned.request_id == want) {
            u.def_pending_id = null;
            features.parseLocationsInto(alloc, owned.json, &locations_data) catch {
                locations_data.count = 0;
            };
            if (locations_data.count == 0) {
                setNotice(s, g, "No definition found");
            } else if (locations_data.count == 1) {
                const loc = locations_data.items[0];
                jumpToUriPosition(s, g, loc.uri(), loc.range.start, true);
            } else {
                populateLocationPreviews(s, g);
                openLocations(s, g, .definitions);
            }
        };
    }

    // 3. Drain references response.
    if (lsp_client.takeResponse(.references)) |resp| {
        var owned = resp;
        defer owned.deinit();
        if (u.refs_pending_id) |want| if (owned.request_id == want) {
            u.refs_pending_id = null;
            features.parseLocationsInto(alloc, owned.json, &locations_data) catch {
                locations_data.count = 0;
            };
            if (locations_data.count == 0) {
                setNotice(s, g, "No references found");
            } else {
                populateLocationPreviews(s, g);
                openLocations(s, g, .references);
            }
        };
    }

    // 4. Drain formatting response (manual Shift+Alt+F or async Format on Save).
    if (lsp_client.takeResponse(.formatting)) |resp| {
        var owned = resp;
        defer owned.deinit();
        if (u.format_pending_id) |want| if (owned.request_id == want) {
            u.format_pending_id = null;
            const then_save = u.format_then_save;
            const edits: []features.TextEdit = features.parseTextEditsResult(alloc, owned.json) catch &.{};
            defer features.freeTextEdits(alloc, edits);
            var changed = false;
            if (edits.len > 0) {
                if (s.editor(g)) |ce| {
                    if (@intFromPtr(ce) == u.format_editor and ce.text_area.revision == u.format_revision) {
                        changed = applyTextEditsToEditor(ce, edits);
                        if (changed) s.autocomplete.dismissed_revision = ce.text_area.revision;
                    }
                }
            }
            if (then_save) {
                finishFormatOnSave(s, g, changed);
            } else {
                setNotice(s, g, if (changed) "Formatted" else "Already formatted");
            }
        };
    }

    // Ensure a pending format-on-save never stalls or loses a save on edit/tab switch/timeout.
    if (u.format_then_save) {
        const active_changed = blk: {
            const ce = s.editor(g) orelse break :blk true;
            break :blk @intFromPtr(ce) != u.format_editor or ce.text_area.revision != u.format_revision;
        };
        if (active_changed or now >= u.format_save_deadline_ms) {
            u.format_pending_id = null;
            lsp_client.cancelRequest(.formatting);
            finishFormatOnSave(s, g, false);
        } else {
            const rem: u32 = @intCast(@max(10, u.format_save_deadline_ms - now + 15));
            g.requestRenderAfter(rem);
        }
    }

    // 5. Drain rename response.
    if (lsp_client.takeResponse(.rename)) |resp| {
        var owned = resp;
        defer owned.deinit();
        if (u.rename_pending_id) |want| if (owned.request_id == want) {
            u.rename_pending_id = null;
            if (features.parseWorkspaceEditResult(alloc, owned.json) catch null) |we_val| {
                var we = we_val;
                defer we.deinit(alloc);
                const touched = applyWorkspaceEdit(s, g, &we);
                if (touched > 0) {
                    var buf: [64]u8 = undefined;
                    const msg = std.fmt.bufPrint(&buf, "Renamed in {d} file{s}", .{ touched, if (touched == 1) "" else "s" }) catch "Renamed";
                    setNotice(s, g, msg);
                } else {
                    setNotice(s, g, "Rename made no changes");
                }
            } else {
                setNotice(s, g, "Cannot rename symbol");
            }
        };
    }

    // 6. Drain code actions response.
    if (lsp_client.takeResponse(.code_action)) |resp| {
        var owned = resp;
        defer owned.deinit();
        if (u.actions_pending_id) |want| if (owned.request_id == want) {
            u.actions_pending_id = null;
            freeStoredActions();
            code_actions = features.parseCodeActionsResult(alloc, owned.json) catch &.{};
            if (code_actions.len == 0) {
                setNotice(s, g, "No code actions");
            } else {
                u.actions_open = true;
                u.actions_selected = 0;
                u.actions_kbd = false;
                u.actions_list.setItemCount(@intCast(code_actions.len));
                u.actions_list.scrollToTop();
                g.requestRender();
            }
        };
    }

    // Expire hover grace timer once the pointer has stayed outside the card + bridge corridor.
    if (u.hover_open and !u.hover_from_keyboard and u.hover_leave_ms > 0) {
        const elapsed = now - u.hover_leave_ms;
        if (elapsed >= hover_dismiss_grace_ms) {
            closeHover(u);
            g.requestRender();
        } else {
            const rem: u32 = @intCast(@max(10, hover_dismiss_grace_ms - elapsed + 10));
            g.requestRenderAfter(rem);
        }
    }

    if (!s.settings.lsp_hover and u.hover_open and !u.hover_from_keyboard) {
        closeHover(u);
    }

    // 7. Mouse dwell hover trigger (fires once per rested identifier after 350ms).
    if (s.settings.lsp_hover and u.mouse_in_editor and s.lsp.status == .ready and s.lsp.capabilities.hover and
        !s.autocomplete.open and !s.problems.open and !s.picker.open and !s.palette.open and !s.find.open and !u.hasModalPopover())
    {
        if (u.mouse_token_start != std.math.maxInt(usize) and u.mouse_hover_sent_token != u.mouse_token_start) {
            const elapsed = now - u.mouse_move_ms;
            if (elapsed >= hover_dwell_ms) {
                if (s.editor(g)) |ce| {
                    const ta = &ce.text_area;
                    const text = ta.getText();
                    if (u.mouse_token_start < text.len) {
                        u.mouse_hover_sent_token = u.mouse_token_start;
                        const pos = protocol.byteOffsetToPosition(text, u.mouse_token_start);
                        const anchor = cursorAnchor(ce, g.resources.text_system, u.mouse_token_start);
                        if (!u.hover_has_diag) {
                            u.hover_anchor_x = anchor.x;
                            u.hover_anchor_end_x = anchor.x + 80;
                            u.hover_anchor_top_y = anchor.top_y;
                            u.hover_anchor_bottom_y = anchor.bottom_y;
                        }
                        u.hover_from_keyboard = false;
                        u.hover_req_editor = @intFromPtr(ce);
                        u.hover_req_token_start = u.mouse_token_start;
                        if (lsp_client.requestHover(s, s.lsp.activePath(), text, ta.revision, pos)) |id| {
                            u.hover_pending_id = id;
                        }
                    }
                }
            } else {
                const rem: u32 = @intCast(@max(10, hover_dwell_ms - elapsed + 10));
                g.requestRenderAfter(rem);
            }
        }
    }
}

// =============================================================================
// Input capture (hover mouse tracking, ⌘+Click, popovers, LSP shortcuts)
// =============================================================================

pub fn capture(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const u = &s.lsp_ui;

    // 1. Active modal popovers take priority.
    if (u.rename_open) return captureRename(s, g, event);
    if (u.locations_open) return captureLocations(s, g, event);
    if (u.actions_open) return captureCodeActions(s, g, event);

    switch (event) {
        .mouse_moved => |ev| {
            handleMouseMoved(s, g, @floatCast(ev.position.x), @floatCast(ev.position.y));
            return false;
        },
        .mouse_exited => {
            u.mouse_in_editor = false;
            u.mouse_token_start = std.math.maxInt(usize);
            u.mouse_hover_sent_token = std.math.maxInt(usize);
            if (u.hover_open and !u.hover_from_keyboard) {
                closeHover(u);
                g.requestRender();
            }
            return false;
        },
        .scroll => {
            if (u.hover_open) {
                closeHover(u);
                g.requestRender();
            }
            return false;
        },
        .mouse_down => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (u.hover_open and !currentHoverRect(u, g).contains(px, py)) {
                closeHover(u);
                g.requestRender();
            }
            // ⌘+Click on an identifier in the code editor -> Go to Definition.
            if (ev.modifiers.cmd and !ev.modifiers.shift and !ev.modifiers.alt and !ev.modifiers.ctrl) {
                if (s.editor(g)) |ce| {
                    if (byteOffsetAtPoint(ce, g.resources.text_system, px, py)) |off| {
                        const text = ce.text_area.getText();
                        const span = identifierSpan(text, off);
                        if (span.end > span.start and s.lsp.status == .ready and s.lsp.capabilities.definition) {
                            requestDefinitionAt(s, g, ce, off);
                            return true;
                        }
                    }
                }
            }
            return false;
        },
        .key_down => |k| {
            const ce = s.editor(g) orelse return false;
            if (!ce.isFocused()) return false;

            // Escape closes an open hover card first.
            if (k.key == .escape and u.hover_open) {
                closeHover(u);
                g.requestRender();
                return true;
            }

            // Global editor LSP shortcuts:
            // F12 -> Go to Definition, Shift+F12 -> Find References
            if (k.key == .f12 and !k.modifiers.cmd and !k.modifiers.ctrl and !k.modifiers.alt) {
                if (k.modifiers.shift) findReferencesCommand(s, g) else gotoDefinitionCommand(s, g);
                return true;
            }
            // F2 -> Rename Symbol
            if (k.key == .f2 and !k.modifiers.cmd and !k.modifiers.ctrl and !k.modifiers.alt and !k.modifiers.shift) {
                renameSymbolCommand(s, g);
                return true;
            }
            // F8 / Shift+F8 -> Next / Previous Diagnostic
            if (k.key == .f8 and !k.modifiers.cmd and !k.modifiers.ctrl and !k.modifiers.alt) {
                stepDiagnostic(s, g, if (k.modifiers.shift) -1 else 1);
                return true;
            }
            // ⌘. -> Code Actions / Quick Fix
            if (k.key == .period and k.modifiers.cmd and !k.modifiers.ctrl and !k.modifiers.alt and !k.modifiers.shift) {
                codeActionsCommand(s, g);
                return true;
            }
            // ⇧⌥F -> Format Document
            if (k.key == .f and k.modifiers.shift and k.modifiers.alt and !k.modifiers.cmd and !k.modifiers.ctrl) {
                formatDocumentCommand(s, g);
                return true;
            }
            // Ctrl+- -> Navigate Back
            if (k.key == .minus and k.modifiers.ctrl and !k.modifiers.cmd and !k.modifiers.alt and !k.modifiers.shift) {
                navigateBackCommand(s, g);
                return true;
            }
            return false;
        },
        else => return false,
    }
}

fn handleMouseMoved(s: *AppState, g: *gooey.Window, px: f32, py: f32) void {
    const u = &s.lsp_ui;
    u.mouse_x = px;
    u.mouse_y = py;

    if (!s.settings.lsp_hover) {
        u.mouse_in_editor = false;
        u.mouse_token_start = std.math.maxInt(usize);
        u.mouse_hover_sent_token = std.math.maxInt(usize);
        if (u.hover_open and !u.hover_from_keyboard) {
            closeHover(u);
            g.requestRender();
        }
        return;
    }

    if (s.autocomplete.open or s.problems.open or s.picker.open or s.palette.open or s.find.open) {
        u.mouse_in_editor = false;
        return;
    }

    // Keep hover open while pointer is inside the card or crossing the bridge
    // corridor between the hovered token and the card (so clicking Quick Fix works).
    if (u.hover_open and !u.hover_from_keyboard and inHoverSafeZone(u, currentHoverRect(u, g), px, py)) {
        u.hover_leave_ms = 0;
        return;
    }

    const ce = s.editor(g) orelse {
        u.mouse_in_editor = false;
        if (u.hover_open and !u.hover_from_keyboard) scheduleHoverDismiss(u, g);
        return;
    };

    const in_bounds = px >= ce.bounds.x and px < ce.bounds.x + ce.bounds.width and
        py >= ce.bounds.y and py < ce.bounds.y + ce.bounds.height;
    u.mouse_in_editor = in_bounds;
    if (!in_bounds) {
        u.mouse_token_start = std.math.maxInt(usize);
        if (u.hover_open and !u.hover_from_keyboard) scheduleHoverDismiss(u, g);
        return;
    }

    // Immediate diagnostic tooltip when hovering a visible diagnostic underline or gutter dot.
    if (s.settings.lsp_diagnostics) {
        if (diagnosticAtPoint(s, ce, g.resources.text_system, px, py)) |hit| {
            u.hover_leave_ms = 0;
            const same_diag = u.hover_open and u.hover_has_diag and
                hover_diag.line == hit.diag.line and hover_diag.character == hit.diag.character and
                std.mem.eql(u8, hover_diag.message(), hit.diag.message());
            if (!same_diag) {
                hover_diag = hit.diag.*;
                u.hover_has_diag = true;
                u.hover_has_doc = false;
                hover_info.text_len = 0;
                u.hover_from_keyboard = false;
                u.hover_anchor_x = hit.anchor_x;
                u.hover_anchor_end_x = hit.anchor_end_x;
                u.hover_anchor_top_y = hit.top_y;
                u.hover_anchor_bottom_y = hit.bottom_y;
                u.hover_open = true;
                g.requestRender();
            }
        } else if (u.hover_open and !u.hover_from_keyboard) {
            // Left the diagnostic/token and outside the card/bridge: dismiss after short grace period.
            scheduleHoverDismiss(u, g);
        }
    } else if (u.hover_open and !u.hover_from_keyboard) {
        scheduleHoverDismiss(u, g);
    }

    // Track identifier under pointer for 350ms dwell LSP hover.
    const next_tok: usize = blk: {
        const off = byteOffsetAtPoint(ce, g.resources.text_system, px, py) orelse break :blk std.math.maxInt(usize);
        const text = ce.text_area.getText();
        const span = identifierSpan(text, off);
        break :blk if (span.end > span.start) span.start else std.math.maxInt(usize);
    };

    if (next_tok != u.mouse_token_start) {
        u.mouse_token_start = next_tok;
        u.mouse_hover_sent_token = std.math.maxInt(usize);
        u.mouse_move_ms = nowMs(g.io);
        if (next_tok != std.math.maxInt(usize) and s.lsp.status == .ready and s.lsp.capabilities.hover) {
            g.requestRenderAfter(@intCast(hover_dwell_ms + 20));
        }
    }
}

fn scheduleHoverDismiss(u: *LspUi, g: *gooey.Window) void {
    if (u.hover_leave_ms == 0) {
        u.hover_leave_ms = nowMs(g.io);
        g.requestRenderAfter(@intCast(hover_dismiss_grace_ms + 15));
    }
}

fn currentHoverRect(u: *const LspUi, g: *gooey.Window) autocomplete.Rect {
    if (u.hover_card_id != 0) {
        if (g.layout.getBoundingBox(u.hover_card_id)) |bb| {
            if (bb.width > 0 and bb.height > 0) {
                return .{ .x = bb.x, .y = bb.y, .w = bb.width, .h = bb.height };
            }
        }
    }
    return u.hover_rect;
}

/// True when `(px, py)` is inside the hover card (with small padding) or within
/// the vertical bridge corridor between the hovered token/diagnostic and the card.
pub fn inHoverSafeZone(u: *const LspUi, r: autocomplete.Rect, px: f32, py: f32) bool {
    if (r.w <= 0 or r.h <= 0) return false;
    // Inside the card itself (with 6px forgiving rim).
    if (px >= r.x - 6 and px <= r.x + r.w + 6 and py >= r.y - 6 and py <= r.y + r.h + 6) return true;
    // Bridge corridor connecting the hovered token/line to the card.
    const bx0 = @min(r.x, u.hover_anchor_x) - 6;
    const bx1 = @max(r.x + r.w, u.hover_anchor_end_x) + 6;
    const by0 = @min(r.y, u.hover_anchor_top_y);
    const by1 = @max(r.y + r.h, u.hover_anchor_bottom_y);
    return px >= bx0 and px <= bx1 and py >= by0 and py <= by1;
}

fn captureRename(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const u = &s.lsp_ui;
    switch (event) {
        .mouse_down => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!u.rename_rect.contains(px, py)) {
                closeRename(s, g);
            }
            return false;
        },
        .key_down => |k| {
            switch (k.key) {
                .@"return", .keypad_enter => {
                    submitRename(s, g);
                    return true;
                },
                .escape => {
                    closeRename(s, g);
                    return true;
                },
                else => return false,
            }
        },
        else => return false,
    }
}

fn captureLocations(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const u = &s.lsp_ui;
    switch (event) {
        .mouse_moved => {
            if (u.locations_kbd) {
                u.locations_kbd = false;
                g.requestRender();
            }
            return false;
        },
        .mouse_down => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!u.locations_rect.contains(px, py)) {
                closeLocations(s, g);
            }
            return false;
        },
        .scroll => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!u.locations_rect.contains(px, py)) return false;
            const dir: f32 = if (builtin.os.tag == .macos) -1.0 else 1.0;
            u.locations_list.scrollBy(@as(f32, @floatCast(ev.delta.y)) * dir);
            g.requestRender();
            return true;
        },
        .key_down => |k| {
            const n = locations_data.count;
            if (n == 0) {
                closeLocations(s, g);
                return true;
            }
            const ctrl = k.modifiers.ctrl;
            switch (k.key) {
                .down => moveLocations(u, 1),
                .up => moveLocations(u, -1),
                .n => if (ctrl) moveLocations(u, 1) else return false,
                .p => if (ctrl) moveLocations(u, -1) else return false,
                .@"return", .keypad_enter => pickLocation(s, g, u.locations_selected),
                .escape => closeLocations(s, g),
                else => return false,
            }
            g.requestRender();
            return true;
        },
        else => return false,
    }
}

fn captureCodeActions(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const u = &s.lsp_ui;
    switch (event) {
        .mouse_moved => {
            if (u.actions_kbd) {
                u.actions_kbd = false;
                g.requestRender();
            }
            return false;
        },
        .mouse_down => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!u.actions_rect.contains(px, py)) {
                closeCodeActions(s, g);
            }
            return false;
        },
        .scroll => |ev| {
            const px: f32 = @floatCast(ev.position.x);
            const py: f32 = @floatCast(ev.position.y);
            if (!u.actions_rect.contains(px, py)) return false;
            const dir: f32 = if (builtin.os.tag == .macos) -1.0 else 1.0;
            u.actions_list.scrollBy(@as(f32, @floatCast(ev.delta.y)) * dir);
            g.requestRender();
            return true;
        },
        .key_down => |k| {
            const n = code_actions.len;
            if (n == 0) {
                closeCodeActions(s, g);
                return true;
            }
            const ctrl = k.modifiers.ctrl;
            switch (k.key) {
                .down => moveActions(u, 1),
                .up => moveActions(u, -1),
                .n => if (ctrl) moveActions(u, 1) else return false,
                .p => if (ctrl) moveActions(u, -1) else return false,
                .@"return", .keypad_enter => pickCodeAction(s, g, u.actions_selected),
                .escape => closeCodeActions(s, g),
                else => return false,
            }
            g.requestRender();
            return true;
        },
        else => return false,
    }
}

fn moveLocations(u: *LspUi, delta: i32) void {
    const n: i32 = @intCast(locations_data.count);
    if (n == 0) return;
    if (!u.locations_kbd) {
        u.locations_kbd = true;
        u.locations_selected = if (delta >= 0) 0 else @intCast(n - 1);
    } else {
        const cur: i32 = @intCast(@min(u.locations_selected, locations_data.count - 1));
        u.locations_selected = @intCast(@mod(cur + delta, n));
    }
    u.locations_list.scrollToItem(u.locations_selected, .nearest);
}

fn moveActions(u: *LspUi, delta: i32) void {
    const n: i32 = @intCast(code_actions.len);
    if (n == 0) return;
    if (!u.actions_kbd) {
        u.actions_kbd = true;
        u.actions_selected = if (delta >= 0) 0 else @intCast(n - 1);
    } else {
        const cur: i32 = @intCast(@min(u.actions_selected, code_actions.len - 1));
        u.actions_selected = @intCast(@mod(cur + delta, n));
    }
    u.actions_list.scrollToItem(u.actions_selected, .nearest);
}

fn openLocations(s: *AppState, g: *gooey.Window, kind: LocationsKind) void {
    const u = &s.lsp_ui;
    closeHover(u);
    autocomplete.reset(&s.autocomplete);
    u.locations_open = true;
    u.locations_kind = kind;
    u.locations_selected = 0;
    u.locations_kbd = false;
    u.locations_list.setItemCount(@intCast(locations_data.count));
    u.locations_list.scrollToTop();
    g.requestRender();
}

// =============================================================================
// Navigation, TextEdit, and WorkspaceEdit application
// =============================================================================

fn pushNavHistory(s: *AppState, g: *gooey.Window) void {
    const path = s.lsp.activePath();
    if (path.len == 0) return;
    const ce = s.editor(g) orelse return;
    const text = ce.text_area.getText();
    const pos = protocol.byteOffsetToPosition(text, @min(ce.text_area.cursor_byte, text.len));
    if (nav_count == max_nav_history) {
        std.mem.copyForwards(NavEntry, nav_history[0 .. max_nav_history - 1], nav_history[1..max_nav_history]);
        nav_count -= 1;
    }
    var entry = &nav_history[nav_count];
    entry.path_len = @min(path.len, entry.path_buf.len);
    @memcpy(entry.path_buf[0..entry.path_len], path[0..entry.path_len]);
    entry.pos = pos;
    nav_count += 1;
}

fn jumpToUriPosition(s: *AppState, g: *gooey.Window, uri: []const u8, pos: protocol.Position, record_history: bool) void {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const canon = lsp.normalizePath(&path_buf, uri);
    if (canon.len == 0) return;
    jumpToPathPosition(s, g, canon, pos, record_history);
}

fn jumpToPathPosition(s: *AppState, g: *gooey.Window, canon_path: []const u8, pos: protocol.Position, record_history: bool) void {
    if (record_history) pushNavHistory(s, g);

    // Same file as active tab?
    if (std.mem.eql(u8, s.lsp.activePath(), canon_path)) {
        if (s.editor(g)) |ce| {
            const byte_off = protocol.positionToByteOffset(ce.text_area.getText(), pos);
            jumpInEditor(ce, byte_off);
            s.tabs.focus = true;
            g.requestRender();
            return;
        }
    }

    // Already open in another tab?
    for (s.tabs.items(), 0..) |*t, i| {
        if (t.node == tabs.untitled or t.node >= s.tree.node_count) continue;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        if (std.mem.eql(u8, lsp.normalizePath(&buf, s.paths[t.node]), canon_path)) {
            tab_actions.select(s, g, @intCast(i));
            if (tabs.editor(g, t.id())) |ce| {
                const byte_off = protocol.positionToByteOffset(ce.text_area.getText(), pos);
                jumpInEditor(ce, byte_off);
            } else {
                const byte_off = protocol.positionToByteOffset(t.source, pos);
                t.pending = .{ .cursor = byte_off, .scroll_y = estimatedScrollY(s, pos.line) };
            }
            s.tabs.focus = true;
            g.requestRender();
            return;
        }
    }

    // Open file from the active workspace tree.
    if (!s.noFolder() and s.tree.node_count > 0) {
        var root_buf: [std.fs.max_path_bytes]u8 = undefined;
        const root = lsp.normalizePath(&root_buf, s.paths[0]);
        if (canon_path.len > root.len + 1 and std.mem.startsWith(u8, canon_path, root) and canon_path[root.len] == '/') {
            const rel = canon_path[root.len + 1 ..];
            if (session.find(s, g.io, rel)) |node| {
                tab_actions.openNew(s, g, node);
                if (s.tabs.active()) |t| {
                    const byte_off = protocol.positionToByteOffset(t.source, pos);
                    t.pending = .{ .cursor = byte_off, .scroll_y = estimatedScrollY(s, pos.line) };
                }
                s.tabs.focus = true;
                g.requestRender();
                return;
            }
        }
    }

    setNotice(s, g, "Definition is outside workspace");
}

fn estimatedScrollY(s: *const AppState, line: u32) f32 {
    const lh = if (s.cell_h > 0) s.cell_h else 18.0;
    return @max(0, @as(f32, @floatFromInt(line)) * lh - lh * 6.0);
}

fn jumpInEditor(ce: *CodeEditorState, byte_off: usize) void {
    const ta = &ce.text_area;
    const text = ta.getText();
    ta.select(null, @min(byte_off, text.len));
    if (ta.line_height > 0 and ta.viewport_height > 0) {
        const row = ta.lineForOffset(ta.cursor_byte);
        const target_y = @as(f32, @floatFromInt(row)) * ta.line_height;
        const ideal = @max(0, target_y - ta.viewport_height * 0.35);
        const clamped = @min(ideal, ta.maxScrollY());
        ta.scroll_offset_y = clamped;
        ta.scroll_target_y = clamped;
    }
}

/// Applies `edits` to an open `CodeEditorState`, preserving undo, cursor `(line, col)`, and scroll.
pub fn applyTextEditsToEditor(ce: *CodeEditorState, edits: []const features.TextEdit) bool {
    const ta = &ce.text_area;
    const original = ta.getText();
    const updated = features.applyTextEdits(alloc, original, edits) catch return false;
    defer alloc.free(updated);
    if (std.mem.eql(u8, original, updated)) return false;

    const old_pos = protocol.byteOffsetToPosition(original, @min(ta.cursor_byte, original.len));
    const old_scroll_y = ta.scroll_offset_y;

    ta.select(0, original.len);
    ta.insertText(updated) catch return false;

    const new_text = ta.getText();
    const new_cursor = protocol.positionToByteOffset(new_text, old_pos);
    ta.select(null, @min(new_cursor, new_text.len));
    const max_y = ta.maxScrollY();
    ta.scroll_offset_y = @min(old_scroll_y, max_y);
    ta.scroll_target_y = ta.scroll_offset_y;
    return true;
}

/// Applies a multi-file `WorkspaceEdit` to open tabs (with undo) and closed workspace files on disk.
/// Returns the number of files actually modified.
pub fn applyWorkspaceEdit(s: *AppState, g: *gooey.Window, we: *const features.WorkspaceEdit) usize {
    var touched: usize = 0;
    for (we.files) |fe| {
        if (fe.edits.len == 0) continue;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const canon = lsp.normalizePath(&path_buf, fe.uri);
        if (canon.len == 0) continue;

        var handled_in_tab = false;
        for (s.tabs.items()) |*t| {
            if (t.node == tabs.untitled or t.node >= s.tree.node_count) continue;
            var tbuf: [std.fs.max_path_bytes]u8 = undefined;
            if (!std.mem.eql(u8, lsp.normalizePath(&tbuf, s.paths[t.node]), canon)) continue;
            if (tabs.editor(g, t.id())) |ce| {
                if (applyTextEditsToEditor(ce, fe.edits)) {
                    s.autocomplete.dismissed_revision = ce.text_area.revision;
                    touched += 1;
                }
                handled_in_tab = true;
                break;
            }
        }
        if (handled_in_tab) continue;

        // Closed file on disk: read, apply edits, write back.
        const disk = std.Io.Dir.readFileAlloc(.cwd(), g.io, canon, alloc, .limited(2 << 20)) catch continue;
        defer alloc.free(disk);
        const updated = features.applyTextEdits(alloc, disk, fe.edits) catch continue;
        defer alloc.free(updated);
        if (!std.mem.eql(u8, disk, updated)) {
            std.Io.Dir.writeFile(.cwd(), g.io, .{ .sub_path = canon, .data = updated }) catch continue;
            touched += 1;
        }
    }
    return touched;
}

fn populateLocationPreviews(s: *AppState, g: *gooey.Window) void {
    for (locations_data.slice(), 0..) |*loc, i| {
        location_previews[i].text_len = 0;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const canon = lsp.normalizePath(&path_buf, loc.uri());
        if (canon.len == 0) continue;

        // Check open tabs first for unsaved edits.
        var found = false;
        for (s.tabs.items()) |*t| {
            if (t.node == tabs.untitled or t.node >= s.tree.node_count) continue;
            var tbuf: [std.fs.max_path_bytes]u8 = undefined;
            if (!std.mem.eql(u8, lsp.normalizePath(&tbuf, s.paths[t.node]), canon)) continue;
            const text: []const u8 = if (tabs.editor(g, t.id())) |ce| ce.getText() else t.source;
            copyPreviewLine(&location_previews[i], text, loc.range.start.line);
            found = true;
            break;
        }
        if (found) continue;

        const disk = std.Io.Dir.readFileAlloc(.cwd(), g.io, canon, alloc, .limited(1 << 20)) catch continue;
        defer alloc.free(disk);
        copyPreviewLine(&location_previews[i], disk, loc.range.start.line);
    }
}

fn copyPreviewLine(out: *LocationPreview, text: []const u8, line_0based: u32) void {
    const start = protocol.positionToByteOffset(text, .{ .line = line_0based, .character = 0 });
    if (start >= text.len) return;
    const rest = text[start..];
    const nl = std.mem.indexOfAny(u8, rest, "\r\n") orelse rest.len;
    const trimmed = std.mem.trim(u8, rest[0..nl], " \t");
    const n = @min(trimmed.len, out.text_buf.len);
    @memcpy(out.text_buf[0..n], trimmed[0..n]);
    out.text_len = n;
}

// =============================================================================
// Geometry & hit-testing helpers
// =============================================================================

pub const Anchor = struct { x: f32, top_y: f32, bottom_y: f32 };

pub fn cursorAnchor(ce: *CodeEditorState, ts: *TextSystem, byte_off: usize) Anchor {
    const ta = &ce.text_area;
    const text = ta.getText();
    const clamped = @min(byte_off, text.len);
    const row = ta.lineForOffset(clamped);
    const row_start = ta.lineStartOffset(row);
    const content = ta.lineContent(row);
    const col = @min(clamped -| row_start, content.len);
    const x_off = measureEditorMono(ts, content[0..col]);
    const top_y = ta.bounds.y + @as(f32, @floatFromInt(row)) * ta.line_height - ta.scroll_offset_y;
    return .{
        .x = ta.bounds.x - ta.scroll_offset_x + ta.rowIndentX(row) + x_off,
        .top_y = top_y,
        .bottom_y = top_y + ta.line_height,
    };
}

/// Maps a window point `(px, py)` inside `ce.text_area` to its nearest UTF-8 byte offset.
pub fn byteOffsetAtPoint(ce: *CodeEditorState, ts: *TextSystem, px: f32, py: f32) ?usize {
    const ta = &ce.text_area;
    if (ta.line_height <= 0) return null;
    if (px < ta.bounds.x or px >= ta.bounds.x + ta.bounds.width) return null;
    if (py < ta.bounds.y or py >= ta.bounds.y + ta.bounds.height) return null;

    const rel_y = py - ta.bounds.y + ta.scroll_offset_y;
    if (rel_y < 0) return null;
    const row: usize = @intFromFloat(@floor(rel_y / ta.line_height));
    if (row >= ta.lineCount()) return null;

    const content = ta.lineContent(row);
    const target_x = px - (ta.bounds.x - ta.scroll_offset_x + ta.rowIndentX(row));
    if (target_x < 0) return null;

    ts.useFont(TextSystem.font_id_mono);
    defer ts.useFont(0);
    const total_w = if (content.len > 0) (ts.measureText(content) catch 0) else 0;
    if (target_x > total_w + 10) return null;

    var best_col: usize = 0;
    var best_dist: f32 = target_x;
    var col: usize = 0;
    while (col <= content.len) : (col += 1) {
        if (col < content.len and (content[col] & 0xc0) == 0x80) continue;
        const w = if (col > 0) (ts.measureText(content[0..col]) catch 0) else 0;
        const d = @abs(target_x - w);
        if (d < best_dist) {
            best_dist = d;
            best_col = col;
        } else if (w > target_x) {
            break;
        }
    }
    return ta.lineStartOffset(row) + best_col;
}

const DiagHit = struct {
    diag: *const protocol.Diagnostic,
    anchor_x: f32,
    anchor_end_x: f32,
    top_y: f32,
    bottom_y: f32,
};

fn diagnosticAtPoint(s: *const AppState, ce: *CodeEditorState, ts: *TextSystem, px: f32, py: f32) ?DiagHit {
    const diags = s.lsp.activeDiagnosticsList();
    if (diags.len == 0) return null;
    const ta = &ce.text_area;
    const lh = ta.line_height;
    if (lh <= 0) return null;
    if (py < ce.bounds.y or py >= ce.bounds.y + ce.bounds.height) return null;

    const rel_y = py - ta.bounds.y + ta.scroll_offset_y;
    if (rel_y < 0) return null;
    const row: usize = @intFromFloat(@floor(rel_y / lh));
    if (row >= ta.lineCount()) return null;

    const text = ta.getText();
    const in_gutter = ce.show_line_numbers and px >= ce.bounds.x and px < ta.bounds.x;
    const row_top = ta.bounds.y + @as(f32, @floatFromInt(row)) * lh - ta.scroll_offset_y;

    var best: ?DiagHit = null;
    for (diags) |*d| {
        const start_byte = protocol.positionToByteOffset(text, .{ .line = d.line, .character = d.character });
        var end_byte = protocol.positionToByteOffset(text, .{ .line = d.end_line, .character = d.end_character });
        if (end_byte <= start_byte) end_byte = identifierSpan(text, start_byte).end;

        const start_row = ta.lineForOffset(start_byte);
        const end_row = ta.lineForOffset(end_byte);
        if (row < start_row or row > end_row) continue;

        if (in_gutter) {
            if (row == start_row) {
                if (best == null or @intFromEnum(d.severity) < @intFromEnum(best.?.diag.severity)) {
                    best = .{ .diag = d, .anchor_x = ta.bounds.x, .anchor_end_x = ta.bounds.x + 80, .top_y = row_top, .bottom_y = row_top + lh };
                }
            }
            continue;
        }

        const row_start = ta.lineStartOffset(row);
        const content = ta.lineContent(row);
        const seg_start = if (row == start_row) @min(start_byte -| row_start, content.len) else 0;
        const seg_end = if (row == end_row) @min(end_byte -| row_start, content.len) else content.len;

        const row_x = ta.bounds.x - ta.scroll_offset_x + ta.rowIndentX(row);
        const x0 = row_x + measureEditorMono(ts, content[0..seg_start]);
        const raw_x1 = if (seg_end > seg_start)
            row_x + measureEditorMono(ts, content[0..seg_end])
        else
            x0 + @max(8, s.cell_w);
        const x1 = @max(raw_x1, x0 + @max(8, s.cell_w));

        if (px >= x0 - 4 and px <= x1 + 4) {
            if (best == null or @intFromEnum(d.severity) < @intFromEnum(best.?.diag.severity)) {
                best = .{ .diag = d, .anchor_x = x0, .anchor_end_x = x1, .top_y = row_top, .bottom_y = row_top + lh };
            }
        }
    }
    return best;
}

pub const Span = struct { start: usize, end: usize };

/// Returns the `[start, end)` byte range of the identifier touching `byte_off`.
pub fn identifierSpan(text: []const u8, byte_off: usize) Span {
    if (text.len == 0) return .{ .start = 0, .end = 0 };
    var p = @min(byte_off, text.len);
    if (p == text.len or !autocomplete.isIdentChar(text[p])) {
        if (p > 0 and autocomplete.isIdentChar(text[p - 1])) {
            p -= 1;
        } else {
            return .{ .start = p, .end = p };
        }
    }
    var s = p;
    while (s > 0 and autocomplete.isIdentChar(text[s - 1])) : (s -= 1) {}
    var e = p + 1;
    while (e < text.len and autocomplete.isIdentChar(text[e])) : (e += 1) {}
    return .{ .start = s, .end = e };
}

/// Finds the next (`dir > 0`) or previous (`dir < 0`) diagnostic index relative to `cur`, wrapping around.
pub fn findDiagnosticStep(diags: []const protocol.Diagnostic, cur: protocol.Position, dir: i2) usize {
    if (diags.len <= 1) return 0;
    if (dir > 0) {
        var best_after: ?usize = null;
        var first_idx: usize = 0;
        for (diags, 0..) |d, i| {
            if (posLess(d.line, d.character, diags[first_idx].line, diags[first_idx].character)) first_idx = i;
            if (posLess(cur.line, cur.character, d.line, d.character)) {
                if (best_after == null or posLess(d.line, d.character, diags[best_after.?].line, diags[best_after.?].character)) {
                    best_after = i;
                }
            }
        }
        return best_after orelse first_idx;
    } else {
        var best_before: ?usize = null;
        var last_idx: usize = 0;
        for (diags, 0..) |d, i| {
            if (posLess(diags[last_idx].line, diags[last_idx].character, d.line, d.character)) last_idx = i;
            if (posLess(d.line, d.character, cur.line, cur.character)) {
                if (best_before == null or posLess(diags[best_before.?].line, diags[best_before.?].character, d.line, d.character)) {
                    best_before = i;
                }
            }
        }
        return best_before orelse last_idx;
    }
}

fn posLess(l1: u32, c1: u32, l2: u32, c2: u32) bool {
    return if (l1 != l2) l1 < l2 else c1 < c2;
}

fn measureEditorMono(ts: *TextSystem, text: []const u8) f32 {
    if (text.len == 0) return 0;
    ts.useFont(TextSystem.font_id_mono);
    defer ts.useFont(0);
    return ts.measureText(text) catch 0;
}

fn nowMs(io: std.Io) i64 {
    return std.Io.Timestamp.now(io, .awake).toMilliseconds();
}

test "identifierSpan extracts symbol at, inside, or right after cursor" {
    const src = "srv.Handle(req)";
    const s1 = identifierSpan(src, 4); // at 'H'
    try std.testing.expectEqualStrings("Handle", src[s1.start..s1.end]);
    const s2 = identifierSpan(src, 10); // right after 'e', before '('
    try std.testing.expectEqualStrings("Handle", src[s2.start..s2.end]);
    const s3 = identifierSpan(src, 11); // at 'r'
    try std.testing.expectEqualStrings("req", src[s3.start..s3.end]);
    const s4 = identifierSpan("   ", 1);
    try std.testing.expectEqual(s4.start, s4.end);
}

test "findDiagnosticStep steps forward and backward in document order with wrap" {
    const diags = [_]protocol.Diagnostic{
        .{ .line = 10, .character = 2 },
        .{ .line = 2, .character = 5 },
        .{ .line = 2, .character = 12 },
    };
    try std.testing.expectEqual(@as(usize, 1), findDiagnosticStep(&diags, .{ .line = 0, .character = 0 }, 1));
    try std.testing.expectEqual(@as(usize, 2), findDiagnosticStep(&diags, .{ .line = 2, .character = 5 }, 1));
    try std.testing.expectEqual(@as(usize, 0), findDiagnosticStep(&diags, .{ .line = 2, .character = 12 }, 1));
    try std.testing.expectEqual(@as(usize, 1), findDiagnosticStep(&diags, .{ .line = 10, .character = 2 }, 1)); // wraps
    try std.testing.expectEqual(@as(usize, 0), findDiagnosticStep(&diags, .{ .line = 0, .character = 0 }, -1)); // wraps back
    try std.testing.expectEqual(@as(usize, 2), findDiagnosticStep(&diags, .{ .line = 10, .character = 2 }, -1));
}

test "applyTextEditsToEditor updates text, preserves cursor position, and supports undo" {
    var editor = CodeEditorState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 300 });
    defer editor.deinit();

    try editor.setText("int x=1;\nreturn x;");
    editor.clearHistory();
    editor.text_area.select(null, 16); // on `return x;`

    const edits = [_]features.TextEdit{
        .{ .range = .{ .start = .{ .line = 0, .character = 4 }, .end = .{ .line = 0, .character = 7 } }, .new_text = @constCast("x = 1") },
    };
    try std.testing.expect(applyTextEditsToEditor(&editor, &edits));
    try std.testing.expectEqualStrings("int x = 1;\nreturn x;", editor.getText());

    _ = editor.handleKey(.z, .{ .cmd = true });
    try std.testing.expectEqualStrings("int x=1;\nreturn x;", editor.getText());
}

test "inHoverSafeZone covers hover card and bridge corridor to hovered token" {
    const u = LspUi{
        .hover_open = true,
        .hover_anchor_x = 180,
        .hover_anchor_end_x = 260,
        .hover_anchor_top_y = 300,
        .hover_anchor_bottom_y = 320,
    };
    const card = autocomplete.Rect{ .x = 180, .y = 196, .w = 420, .h = 100 };
    // Inside card (e.g. Quick Fix button on the right side).
    try std.testing.expect(inHoverSafeZone(&u, card, 560, 270));
    // Across the 4px gap between token line and card bottom.
    try std.testing.expect(inHoverSafeZone(&u, card, 220, 298));
    try std.testing.expect(inHoverSafeZone(&u, card, 400, 298));
    // Far below or outside horizontally.
    try std.testing.expect(!inHoverSafeZone(&u, card, 220, 350));
    try std.testing.expect(!inHoverSafeZone(&u, card, 50, 250));
}
