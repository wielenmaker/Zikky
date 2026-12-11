//! A small ghost icon button, like gpui-kit's `Button::ghost().small().icon(…)`.

const gooey = @import("gooey");
const theme = @import("../theme.zig");
const clickable = @import("clickable.zig");
const icons = @import("icons.zig");
const IconView = @import("icon_view.zig").IconView;

const ui = gooey.ui;
const Cx = gooey.Cx;

const size: f32 = 24;
pub const IconButton = struct {
    icon: icons.Icon,
    on_click: ui.HandlerRef,
    icon_size: f32 = 16,

    pub fn render(self: @This(), cx: *Cx) void {
        cx.render(clickable.box(.{ .hover = theme.color.sidebar_accent, .on_click = self.on_click }, .{
            .width = size,
            .height = size,
            .corner_radius = 6,
            .alignment = .{ .main = .center, .cross = .center },
        }, .{
            IconView{ .icon = self.icon, .size = self.icon_size, .color = theme.color.muted },
        }));
    }
};
