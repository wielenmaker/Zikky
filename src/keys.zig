//! Where keys and clicks go first (`Window.key_capture`), before the focused
//! widget: quick open and the command palette while they show, rename, sidebar
//! trackpad swipes, then the terminal (clicks, the wheel, and keys while
//! focused), the find bar, vim in the editor, and editor auto-indentation and
//! auto-closing pairs.

const gooey = @import("gooey");
const AppState = @import("state.zig").AppState;
const picker = @import("overlays/picker.zig");
const palette = @import("overlays/palette.zig");
const autocomplete = @import("overlays/autocomplete.zig");
const problems = @import("overlays/problems.zig");
const lsp_ui = @import("overlays/lsp_ui.zig");
const find = @import("editor/find.zig");
const indent = @import("editor/indent.zig");
const pairs = @import("editor/pairs.zig");
const terminal = @import("terminal/terminal.zig");
const vim = @import("vim/vim.zig");
const rename = @import("tree/rename.zig");
const swipe = @import("tree/swipe.zig");

pub fn capture(g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const s = g.getRootState(AppState) orelse return false;
    if (s.picker.open) return picker.capture(g, event);
    if (s.palette.open) return palette.capture(g, event);
    if (rename.capture(g, event)) return true;
    if (swipe.capture(s, g, event)) return true;
    if (terminal.capture(s, g, event)) return true;
    if (s.find.open and find.capture(g, event)) return true;
    if (problems.capture(s, g, event)) return true;
    if (autocomplete.capture(s, g, event)) return true;
    if (lsp_ui.capture(s, g, event)) return true;
    if (s.settings.vim_mode and vim.capture(g, event)) return true;
    if (indent.capture(s, g, event)) return true;
    return pairs.capture(s, g, event);
}
