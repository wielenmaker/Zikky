//! Right side: the tab bar, then a rounded white container holding the code editor.

const std = @import("std");
const gooey = @import("gooey");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const code_style = @import("../ui/code_style.zig");
const picker = @import("../overlays/picker.zig");
const TabBar = @import("tab_bar.zig").TabBar;
const vim = @import("../vim/vim.zig");
const tabs = @import("tabs.zig");
const syntax = @import("../syntax/syntax.zig");
const FindBar = @import("find_bar.zig").FindBar;
const DiagnosticsOverlay = @import("diagnostics_overlay.zig").DiagnosticsOverlay;
const Footer = @import("footer.zig").Footer;
const terminal = @import("../terminal/terminal.zig");
const TermPanel = @import("../terminal/term_view.zig").TermPanel;

const ui = gooey.ui;
const Cx = gooey.Cx;

const padding: f32 = 16;

/// Exact geometry of `EditorPanel`'s stacked regions for one frame.
pub const Layout = struct {
    left: f32,
    width: f32,
    fill: bool,
    top: f32,
    editor_h: f32,
    term_h: f32,
    footer_h: f32,
    term_rect: ?terminal.Rect,
};

pub fn computeLayout(
    panel_w: f32,
    panel_h: f32,
    sidebar_open: bool,
    tab_count: u8,
    term_open: bool,
    term_requested_h: f32,
) Layout {
    const left: f32 = if (sidebar_open) 0 else theme.inset;
    const width = @max(0, panel_w - theme.inset - left);
    // No file open: the container takes the tab bar's row too (not under the hidden sidebar's buttons).
    const fill = tab_count == 0 and sidebar_open;
    const top: f32 = if (fill) theme.inset else theme.titlebar_height;
    const footer_h = theme.footer_height;
    const below = @max(0, panel_h - top - footer_h);
    // The editor keeps at least `terminal.min_editor`; the terminal gets the rest it asked for.
    const max_term = @max(terminal.min_height, below - terminal.min_editor - theme.inset);
    const avail_term = @max(0, below - theme.inset);
    const term_h: f32 = if (term_open) @min(avail_term, std.math.clamp(term_requested_h, terminal.min_height, max_term)) else 0;
    const editor_h = if (term_open) @max(0, below - term_h - theme.inset) else below;
    const term_rect: ?terminal.Rect = if (term_open) .{
        .x = (if (sidebar_open) theme.sidebar_width else 0) + left,
        .y = top + editor_h + theme.inset,
        .w = width,
        .h = term_h,
    } else null;
    return .{
        .left = left,
        .width = width,
        .fill = fill,
        .top = top,
        .editor_h = editor_h,
        .term_h = term_h,
        .footer_h = footer_h,
        .term_rect = term_rect,
    };
}

/// Syncs `s.lsp` with the active tab safely, handling `tabs.untitled` and empty trees
/// without indexing `s.paths[t.node]` out of bounds.
pub fn syncActiveTab(s: *AppState) void {
    if (s.tabs.active()) |t| {
        if (t.node == tabs.untitled) {
            s.lsp.syncActiveFile(t.untitledName(), "");
        } else if (t.node < s.tree.node_count) {
            s.lsp.syncActiveFile(s.tabName(t), s.paths[t.node]);
        } else {
            s.lsp.syncActiveFile(null, null);
        }
    } else {
        s.lsp.syncActiveFile(null, null);
    }
}

/// The area right of the sidebar; insets the container on every side the
/// window edge touches (the left too once the sidebar is hidden). The shown
/// tab's terminal (⌘J) sits below it in a container of its own, the inset
/// between them a divider to drag, with a grip and the ↕ pointer; the calm
/// status footer sits at the bottom.
pub const EditorPanel = struct {
    width: f32,
    height: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        syncActiveTab(s);
        const term = terminal.slot(s).open;
        const l = computeLayout(self.width, self.height, s.sidebar_open, s.tabs.count, term, s.term.height);
        if (l.term_rect) |r| s.term.rect = r;
        cx.render(ui.box(.{ .width = self.width, .height = self.height }, .{
            ui.when(!l.fill, .{TabBar{ .width = self.width }}),
            ui.box(.{
                .padding = .{ .each = .{ .top = if (l.fill) theme.inset else 0, .right = theme.inset, .bottom = 0, .left = l.left } },
            }, .{
                Container{ .width = l.width, .height = l.editor_h },
                ui.when(term, .{ Divider{ .width = l.width }, TermPanel{ .width = l.width, .height = l.term_h } }),
            }),
            Footer{ .width = self.width, .left = l.left },
        }));
    }
};

/// The inset above the terminal: a grip that darkens under the pointer or
/// while dragged (`terminal.capture` does the dragging).
const Divider = struct {
    width: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const id = cx.idFor(null);
        const active = s.term.drag or cx.window().isHoveredOrDescendant(id.id);
        cx.render(ui.box_with_layout_id(id, .{
            .width = self.width,
            .height = theme.inset,
            .cursor = .resize_row,
            .alignment = .{ .main = .center, .cross = .center },
        }, .{ui.box(.{
            .width = 36,
            .height = 4,
            .corner_radius = 2,
            .background = if (active) theme.color.muted.withAlpha(0.8) else theme.color.border,
        }, .{})}));
    }
};

const Container = struct {
    width: f32,
    height: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const tab = s.tabs.active();
        const id = if (tab) |t| t.id() else tabs.empty_id;
        // A tab's cursor and scroll go in once its editor has been laid out.
        if (tab) |t| if (t.pending) |v| if (tabs.editor(cx.window(), id)) |ce| {
            t.pending = null;
            ce.setText(t.source) catch {};
            ce.text_area.cursor_byte = @min(v.cursor, t.source.len);
            ce.text_area.scroll_offset_y = @min(v.scroll_y, ce.text_area.maxScrollY());
            ce.text_area.scroll_target_y = ce.text_area.scroll_offset_y;
        };
        cx.render(ui.box(.{
            .width = self.width,
            .height = self.height,
            .background = theme.color.background,
            .corner_radius = theme.radius_lg,
            .border_width = .{ .all = 1 },
            .border_color = theme.color.border.withAlpha(0.8),
            .shadow = theme.shadow_xs,
            .padding = .{ .each = .{ .top = theme.editor_top, .right = 0, .bottom = padding, .left = 0 } },
        }, .{ui.when(!s.picker.open, .{
            // Hidden under quick open: text widgets draw above floating cards.
            code_style.editor(.{
                .id = id,
                .bind = if (tab) |t| &t.source else &tabs.scratch,
                .placeholder = if (tab) |t| t.placeholder else "Type something...",
                // Full width: the scrollbar's lane (6 + 5 × 2) is where long lines wrap,
                // 16pt before the right edge, with the bar 5pt from it.
                .width = self.width - 2,
                .soft_wrap = s.settings.soft_wrap,
                .show_line_numbers = s.settings.line_numbers,
                .height = @max(0, self.height - 2 - theme.editor_top - padding),
                .highlighter = if (tab) |t| syntax.forName(s.tabName(t)) else null,
                // Room for four digits at any zoom, within gooey's gutter cap.
                .gutter_width = @min(gooey.widgets.code_editor_state.MAX_GUTTER_WIDTH, 48 * s.settings.font_size / theme.mono_font_size),
                .language_mode = if (s.lsp.language_display.len > 0) s.lsp.language_display else "Plain Text",
                .current_line_background = theme.color.current_line,
                .current_line_number_color = theme.color.foreground,
                .cursor_color = if (theme.color.dark) gooey.Color.hex(0xffffff) else gooey.Color.hex(0x4b4a52),
            }),
            ui.when(s.find.open, .{FindBar{}}),
            DiagnosticsOverlay{ .container_w = self.width },
        })}));
        if (!s.picker.open) if (tabs.editor(cx.window(), id)) |ce| prepare(s, cx.window(), ce, id);
    }
};

/// Once the editor exists: vim's block cursor, the caret glide, a new one's text (its view
/// follows next frame), the focus it inherits.
fn prepare(s: *AppState, g: *gooey.Window, ce: *gooey.widgets.CodeEditorState, id: []const u8) void {
    if (s.settings.vim_mode and vim.vim.visual() and !ce.text_area.hasSelection()) vim.vim.mode = .normal;
    ce.text_area.cursor_block = s.settings.vim_mode and vim.vim.mode == .normal;
    ce.text_area.cursor_glide = s.settings.smooth_caret;
    if (s.tabs.active()) |t| if (t.pending != null) {
        ce.setText(t.source) catch {};
        g.requestRender();
    };
    if (s.tabs.focus) {
        s.tabs.focus = false;
        g.focusWidget(id);
    }
}

test "editor panel layout math with footer and terminal" {
    // 1. Sidebar open, tab open, terminal closed.
    const a = computeLayout(1020, 820, true, 1, false, 260);
    try std.testing.expect(!a.fill);
    try std.testing.expectEqual(@as(f32, 0), a.left);
    try std.testing.expectEqual(@as(f32, 1020 - theme.inset), a.width);
    try std.testing.expectEqual(theme.titlebar_height, a.top);
    try std.testing.expectEqual(@as(f32, 820 - theme.titlebar_height - theme.footer_height), a.editor_h);
    try std.testing.expectEqual(@as(f32, 0), a.term_h);
    try std.testing.expectEqual(@as(?terminal.Rect, null), a.term_rect);

    // 2. Sidebar open, tab open, terminal open: exact vertical sum and divider alignment.
    const b = computeLayout(1020, 820, true, 1, true, 260);
    try std.testing.expectEqual(@as(f32, 820), b.top + b.editor_h + theme.inset + b.term_h + b.footer_h);
    const br = b.term_rect.?;
    try std.testing.expectEqual(theme.sidebar_width, br.x);
    try std.testing.expectEqual(b.top + b.editor_h + theme.inset, br.y);
    try std.testing.expectEqual(@as(f32, 820 - theme.footer_height), br.y + br.h);

    // 3. Sidebar open, no tabs (`fill` mode), terminal open.
    const c = computeLayout(1020, 820, true, 0, true, 260);
    try std.testing.expect(c.fill);
    try std.testing.expectEqual(theme.inset, c.top);
    try std.testing.expectEqual(@as(f32, 820), c.top + c.editor_h + theme.inset + c.term_h + c.footer_h);
    try std.testing.expectEqual(@as(f32, 820 - theme.footer_height), c.term_rect.?.y + c.term_rect.?.h);

    // 4. Sidebar hidden, tab open, terminal open: left inset mirrors right inset.
    const d = computeLayout(1280, 820, false, 1, true, 260);
    try std.testing.expect(!d.fill);
    try std.testing.expectEqual(theme.inset, d.left);
    try std.testing.expectEqual(@as(f32, 1280 - 2 * theme.inset), d.width);
    try std.testing.expectEqual(theme.inset, d.term_rect.?.x);
    try std.testing.expectEqual(@as(f32, 820), d.top + d.editor_h + theme.inset + d.term_h + d.footer_h);

    // 5. Large requested terminal height clamps so editor keeps at least `terminal.min_editor`.
    const e = computeLayout(720, 480, false, 1, true, 999);
    try std.testing.expectEqual(terminal.min_editor, e.editor_h);
    try std.testing.expectEqual(@as(f32, 480), e.top + e.editor_h + theme.inset + e.term_h + e.footer_h);
    try std.testing.expectEqual(@as(f32, 480 - theme.footer_height), e.term_rect.?.y + e.term_rect.?.h);
}

test "syncActiveTab handles untitled tabs, real files, and empty state safely" {
    var s = AppState{};

    // No open tabs -> no active file in LSP status view.
    syncActiveTab(&s);
    const none_view = s.lsp.statusView();
    try std.testing.expect(!none_view.has_file);
    try std.testing.expectEqualStrings("", none_view.language_display);

    // Open two untitled tabs (`Untitled` and `Untitled 2`) with `tabs.untitled` sentinel.
    const first_untitled = s.tabs.insert(tabs.untitled).?;
    s.tabs.current = first_untitled;
    syncActiveTab(&s);
    const first_view = s.lsp.statusView();
    try std.testing.expect(first_view.has_file);
    try std.testing.expectEqualStrings("plaintext", first_view.language_id);
    try std.testing.expectEqualStrings("Plain Text", first_view.language_display);
    try std.testing.expectEqualStrings("", first_view.server_name);
    try std.testing.expectEqual(@as(u32, 0), first_view.diagnostics.total());

    const second_untitled = s.tabs.insert(tabs.untitled).?;
    s.tabs.current = second_untitled;
    syncActiveTab(&s);
    try std.testing.expectEqualStrings("Untitled 2", s.lsp.activeName());
    try std.testing.expectEqualStrings("", s.lsp.activePath());
    try std.testing.expectEqualStrings("Plain Text", s.lsp.statusView().language_display);

    // Add a real Zig file node and attach diagnostics to it.
    const root_node = s.add(null, "proj", "/tmp/proj", true).?;
    const zig_node = s.add(root_node, "main.zig", "/tmp/proj/main.zig", false).?;
    s.lsp.setDiagnostics("file:///tmp/proj/main.zig", .{ .errors = 1, .warnings = 2 });

    const zig_tab = s.tabs.insert(zig_node).?;
    s.tabs.current = zig_tab;
    syncActiveTab(&s);
    const zig_view = s.lsp.statusView();
    try std.testing.expect(zig_view.has_file);
    try std.testing.expectEqualStrings("zig", zig_view.language_id);
    try std.testing.expectEqualStrings("Zig", zig_view.language_display);
    try std.testing.expectEqualStrings("zls", zig_view.server_name);
    try std.testing.expectEqual(@as(u32, 1), zig_view.diagnostics.errors);
    try std.testing.expectEqual(@as(u32, 2), zig_view.diagnostics.warnings);

    // Switching back to "Untitled 2" clears active diagnostics and resets language safely.
    s.tabs.current = second_untitled;
    syncActiveTab(&s);
    const back_view = s.lsp.statusView();
    try std.testing.expect(back_view.has_file);
    try std.testing.expectEqualStrings("Plain Text", back_view.language_display);
    try std.testing.expectEqualStrings("", back_view.server_name);
    try std.testing.expectEqual(@as(u32, 0), back_view.diagnostics.total());
}

test "TextAreaState mouse drag, shift-click, double-click word, triple-click line, and gutter drag" {
    const TextAreaState = gooey.widgets.TextAreaState;
    var ta = TextAreaState.init(std.testing.allocator, .{ .x = 0, .y = 0, .width = 400, .height = 200 });
    defer ta.deinit();
    ta.line_height = 20;
    ta.viewport_height = 200;
    try ta.setText("hello world\nfoo_bar(baz)\nlast line");

    // 1. Single click + drag forward, then drag backward past anchor, then back to anchor.
    ta.applyPressAt(0, 6, 6, 1, false);
    try std.testing.expect(!ta.hasSelection());
    try std.testing.expectEqual(@as(usize, 6), ta.cursor_byte);

    ta.applyDragAt(0, 11, 11);
    try std.testing.expectEqual(@as(?usize, 6), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 11), ta.cursor_byte);

    ta.applyDragAt(0, 0, 0);
    try std.testing.expectEqual(@as(?usize, 6), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 0), ta.cursor_byte);

    ta.applyDragAt(0, 6, 6);
    try std.testing.expect(!ta.hasSelection());

    // 2. Shift+click extends selection from current cursor (6 -> 15).
    ta.applyPressAt(1, 3, 15, 1, true);
    try std.testing.expectEqual(@as(?usize, 6), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 15), ta.cursor_byte);

    // 3. Double-click selects word ("foo_bar" at 12..19), dragging backward extends by words.
    ta.applyPressAt(1, 2, 14, 2, false);
    try std.testing.expectEqual(@as(?usize, 12), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 19), ta.cursor_byte);

    ta.applyDragAt(0, 8, 8); // inside "world" (6..11)
    try std.testing.expectEqual(@as(?usize, 19), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 6), ta.cursor_byte);

    // 4. Triple-click selects logical line 1 ("foo_bar(baz)\n", 12..25), dragging down extends to line 2.
    ta.applyPressAt(1, 4, 16, 3, false);
    try std.testing.expectEqual(@as(?usize, 12), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 25), ta.cursor_byte);

    ta.applyDragAt(2, 2, 27); // inside "last line" (25..34)
    try std.testing.expectEqual(@as(?usize, 12), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 34), ta.cursor_byte);

    // 5. Gutter selectLine + startLineDrag extends cleanly across lines.
    ta.selectLine(1);
    ta.startLineDrag();
    ta.applyDragAt(0, 0, 0);
    try std.testing.expectEqual(@as(?usize, 25), ta.selection_anchor);
    try std.testing.expectEqual(@as(usize, 0), ta.cursor_byte);

    // 6. Fast press + drag + release keeps both pending_click and pending_drag queued.
    ta.beginMouseSelect(10, 10, 1, false);
    ta.updateMouseSelect(50, 30);
    ta.endMouseSelect();
    try std.testing.expect(!ta.mouse_selecting);
    try std.testing.expect(ta.pending_click != null);
    try std.testing.expect(ta.pending_drag != null);
}
