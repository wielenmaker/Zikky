//! The row above the editor container, level with the traffic lights: a tab
//! per open file (the shown one a pill like Rex's), and the show button when
//! the sidebar is hidden.

const gooey = @import("gooey");
const components = @import("gooey-components");
const theme = @import("../theme.zig");
const titlebar = @import("../titlebar.zig");
const AppState = @import("../state.zig").AppState;
const tab_actions = @import("tab_actions.zig");
const file_kind = @import("../ui/file_kind.zig");
const icons = @import("../ui/icons.zig");
const IconButton = @import("../ui/icon_button.zig").IconButton;
const IconView = @import("../ui/icon_view.zig").IconView;
const FileIcon = @import("../ui/file_icon.zig").FileIcon;
const fade_label = @import("../ui/fade_label.zig");
const clickable = @import("../ui/clickable.zig");
const glass_pill = @import("../ui/glass_pill.zig");

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const Lucide = components.Lucide;

const height: f32 = 30;
/// Long names are cut to this width and fade out; the other tabs share what
/// the shown one leaves, and below `min_label` show only their logo.
const max_label: f32 = 152;
const min_label: f32 = 48;
/// A tab's width besides its label: padding, icon, gaps and ×.
const chrome: f32 = 68;
const gap: f32 = 4;

pub const TabBar = struct {
    width: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        // Hidden sidebar: the show button takes the hide button's place.
        const left = titlebar.left(cx.window());
        cx.render(ui.box(.{
            .fill_width = true,
            .height = theme.titlebar_height,
            .direction = .row,
            .gap = gap,
            .alignment = .{ .cross = .center },
            .padding = .{ .each = .{ .top = 0, .right = 0, .bottom = 0, .left = if (s.sidebar_open) 0 else left } },
        }, .{
            ui.when(!s.sidebar_open, .{IconButton{ .icon = icons.sidebar_left, .on_click = cx.command(AppState.toggleSidebar) }}),
            Tabs{ .width = self.width - if (s.sidebar_open) 0 else left + 24 + gap },
        }));
    }
};

const Tabs = struct {
    width: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const s = cx.state(AppState);
        const others: f32 = @floatFromInt(s.tabs.count -| 1);
        const rest = self.width - theme.inset - chrome - max_label - gap * (others + 1);
        const label = @min(rest / @max(others, 1) - chrome, max_label);
        for (s.tabs.items(), 0..) |t, i| {
            const index: u8 = @intCast(i);
            const shown = index == s.tabs.current;
            cx.render(Tab{ .name = s.tabName(&t), .index = index, .shown = shown, .max_label = if (shown) max_label else if (label < min_label) 0 else label });
        }
    }
};

const Tab = struct {
    name: []const u8,
    index: u8,
    shown: bool,
    /// 0: only the logo.
    max_label: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        const kind = file_kind.of(self.name);
        const on_click = cx.commandWith(self.index, tab_actions.select);
        const pill_props = ui.Box{
            .height = height,
            .direction = .row,
            .gap = 7,
            .alignment = .{ .cross = .center },
            .padding = .{ .each = .{ .top = 0, .right = if (self.max_label == 0) 11 else 4, .bottom = 0, .left = 11 } },
            .corner_radius = height / 2,
        };
        const content = .{
            FileIcon{ .kind = kind, .size = 15 },
            ui.when(self.max_label > 0, .{
                fade_label.FadeLabel{
                    .text = self.name,
                    .max_width = self.max_label,
                    .color = if (self.shown) theme.color.tab_fg else theme.color.muted,
                    .paint = if (self.shown) fade_label.fadeTo("tab_bg") else fade_label.fadeTo("sidebar_bg"),
                },
                TabCloseButton{ .on_click = cx.commandWith(self.index, tab_actions.close) },
            }),
        };
        if (self.shown) {
            cx.render(glass_pill.box(on_click, pill_props, content));
        } else {
            const hover_tint = if (theme.color.dark) Color.rgba(1, 1, 1, 0.05) else Color.rgba(1, 1, 1, 0.35);
            cx.render(clickable.box(.{
                .fill = Color.transparent,
                .hover = hover_tint,
                .on_click = on_click,
            }, pill_props, content));
        }
    }
};

/// Concentric circular close button inside a 30pt tab pill (22pt diameter,
/// 4pt inset from the 15pt capsule end -> 11pt concentric radius).
const TabCloseButton = struct {
    on_click: ui.HandlerRef,

    pub fn render(self: @This(), cx: *Cx) void {
        const hover = if (theme.color.dark) Color.rgba(1, 1, 1, 0.11) else Color.rgba(0, 0, 0, 0.06);
        cx.render(clickable.box(.{ .hover = hover, .on_click = self.on_click }, .{
            .width = 22,
            .height = 22,
            .corner_radius = 11,
            .alignment = .{ .main = .center, .cross = .center },
        }, .{
            IconView{ .icon = icons.Icon.simple(Lucide.x), .size = 13, .color = theme.color.muted },
        }));
    }
};
