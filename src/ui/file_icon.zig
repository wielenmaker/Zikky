//! A file's icon from the custom duotone icon set (`icons.zig`).
//! Used identically by the sidebar tree, quick open, and tab bar.

const gooey = @import("gooey");
const file_kind = @import("file_kind.zig");
const IconView = @import("icon_view.zig").IconView;

const Cx = gooey.Cx;
const Color = gooey.Color;

pub const FileIcon = struct {
    kind: file_kind.Kind,
    size: f32,
    /// Optional color override (defaults to the kind's color).
    color: ?Color = null,

    pub fn render(self: @This(), cx: *Cx) void {
        cx.render(IconView{
            .icon = self.kind.icon,
            .size = self.size,
            .color = self.color orelse self.kind.color,
        });
    }
};
