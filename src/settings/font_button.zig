//! The font and font-weight controls: current value in a pill with up/down
//! chevrons, opening a native menu (`font_actions.pick`, `font_actions.pickWeight`).

const gooey = @import("gooey");
const components = @import("gooey-components");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const editor_font = @import("../editor/editor_font.zig");
const font_actions = @import("../editor/font_actions.zig");

const ui = gooey.ui;
const Cx = gooey.Cx;
const Svg = components.Svg;
const Lucide = components.Lucide;

pub const FontButton = struct {
    pub fn render(_: @This(), cx: *Cx) void {
        cx.render(SelectPill{
            .label = cx.state(AppState).settings.font,
            .on_click = cx.command(font_actions.pick),
        });
    }
};

pub const FontWeightButton = struct {
    pub fn render(_: @This(), cx: *Cx) void {
        cx.render(SelectPill{
            .label = editor_font.weightLabel(cx.state(AppState).settings.font_weight),
            .on_click = cx.command(font_actions.pickWeight),
        });
    }
};

const SelectPill = struct {
    label: []const u8,
    on_click: ui.HandlerRef,

    pub fn render(self: @This(), cx: *Cx) void {
        const t = theme.color.settings;
        cx.render(ui.box(.{
            .height = 24,
            .corner_radius = 6,
            .background = t.input_bg,
            .border_width = .{ .all = 1 },
            .border_color = t.input_border,
            .hover_background = t.selected,
            .direction = .row,
            .alignment = .{ .cross = .center },
            .padding = .{ .each = .{ .top = 0, .right = 6, .bottom = 0, .left = 10 } },
            .gap = 6,
            .on_click_handler = self.on_click,
        }, .{
            ui.text(self.label, .{ .size = theme.settings.text_size, .color = t.label }),
            Svg{ .path = Lucide.chevrons_up_down, .size = 12, .no_fill = true, .stroke_color = theme.color.muted, .stroke_width = 1.6 },
        }));
    }
};
