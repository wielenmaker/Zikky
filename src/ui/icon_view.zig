//! Renders a 24x24 duotone `icons.Icon` (one or more stacked stroke/fill layers)
//! without consuming floating-root slots.

const gooey = @import("gooey");
const components = @import("gooey-components");
const icons = @import("icons.zig");

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const Svg = components.Svg;

pub const IconView = struct {
    icon: icons.Icon,
    size: f32,
    color: Color,

    pub fn render(self: @This(), cx: *Cx) void {
        if (self.icon.layers.len == 0) {
            cx.render(ui.box(.{ .width = self.size, .height = self.size }, .{}));
            return;
        }
        if (self.icon.layers.len == 1) {
            renderLayer(self.icon.layers[0], self.size, self.color, self.icon.stroke_ratio, cx);
            return;
        }
        // Stack layers at (0, 0) via 0-width flow wrappers so we never consume
        // floating-root slots and always obey parent scroll scissors.
        cx.render(ui.box(.{ .width = self.size, .height = self.size, .direction = .row }, .{
            Layers{ .icon = self.icon, .size = self.size, .color = self.color },
        }));
    }
};

const Layers = struct {
    icon: icons.Icon,
    size: f32,
    color: Color,

    pub fn render(self: @This(), cx: *Cx) void {
        for (self.icon.layers) |layer| {
            cx.render(ui.box(.{ .width = 0, .height = self.size }, .{
                LayerSvg{ .layer = layer, .size = self.size, .color = self.color, .stroke_ratio = self.icon.stroke_ratio },
            }));
        }
    }
};

const LayerSvg = struct {
    layer: icons.Layer,
    size: f32,
    color: Color,
    stroke_ratio: f32,

    pub fn render(self: @This(), cx: *Cx) void {
        renderLayer(self.layer, self.size, self.color, self.stroke_ratio, cx);
    }
};

fn renderLayer(layer: icons.Layer, size: f32, color: Color, stroke_ratio: f32, cx: *Cx) void {
    const c = color.withAlpha(color.a * layer.alpha);
    if (layer.fill) {
        cx.render(Svg{ .path = layer.path, .size = size, .viewbox = 24, .color = c });
    } else {
        cx.render(Svg{
            .path = layer.path,
            .size = size,
            .viewbox = 24,
            .no_fill = true,
            .stroke_color = c,
            .stroke_width = @max(1.0, size * stroke_ratio),
        });
    }
}
