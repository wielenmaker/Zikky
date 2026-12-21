//! Colors and sizes, taken from Onyx's light and dark themes and layout.
//! `color` is the palette in use; `appearance.zig` switches it.

const gooey = @import("gooey");
const Color = gooey.Color;

pub const Palette = struct {
    dark: bool,
    sidebar_bg: Color,
    sidebar_fg: Color,
    sidebar_accent: Color,
    sidebar_border: Color,
    background: Color,
    foreground: Color,
    muted: Color,
    border: Color,
    primary: Color,
    selection: Color,
    /// The tab pill: a shade off the window background, like Rex.
    tab_bg: Color,
    tab_fg: Color,
    tab_ring: Color,
    current_line: Color,
    scrollbar: Color,
    /// Under quick open.
    dim: Color,
    /// Floating cards (quick open, the find bar).
    card_shadow: Color,
    syntax: Syntax,
    settings: Settings,
    /// The terminal's 16 ANSI colors (black, red, green, yellow, blue,
    /// magenta, cyan, white, then their bright forms), readable on `background`.
    ansi: [16]Color,
};

/// Syntax colors, muted to sit on the container like the file icons.
pub const Syntax = struct {
    comment: Color,
    string: Color,
    number: Color,
    keyword: Color,
    type: Color,
    call: Color,
    /// YAML / JSON / TOML keys, CSS properties.
    key: Color,
    tag: Color,
    attr: Color,
    heading: Color,
    link: Color,
    code: Color,
    emphasis: Color,
    /// List and quote markers, code fences, rules.
    punct: Color,
    variable: Color,
    added: Color,
    removed: Color,
};

/// The settings window, matching Rex's.
pub const Settings = struct {
    sidebar_bg: Color,
    selected: Color,
    search_bg: Color,
    content_bg: Color,
    group_bg: Color,
    divider: Color,
    control_bg: Color,
    toggle_off: Color,
    accent: Color,
    title: Color,
    label: Color,
    input_bg: Color,
    input_border: Color,
};

pub const light = Palette{
    .dark = false,
    .sidebar_bg = Color.hex(0xf4f3f1),
    .sidebar_fg = Color.hex(0x2b2a30),
    .sidebar_accent = Color.hex(0xe9e7e3),
    .sidebar_border = Color.hex(0xe6e4e0),
    .background = Color.hex(0xffffff),
    .foreground = Color.hex(0x1f1f23),
    .muted = Color.hex(0x76757f),
    .border = Color.hex(0xe7e6ea),
    .primary = Color.hex(0x007aff),
    .selection = Color.hex(0x007aff).withAlpha(0.16),
    .tab_bg = Color.hex(0xf6f5f3),
    .tab_fg = Color.hex(0x34393f),
    .tab_ring = Color.hex(0xd2d2d2),
    .current_line = Color.hex(0xf4f3f1).withAlpha(0.6),
    .scrollbar = Color.rgba(0, 0, 0, 0.2),
    .dim = Color.rgba(0, 0, 0, 0.25),
    .card_shadow = Color.rgba(0, 0, 0, 0.18),
    .syntax = .{
        .comment = Color.hex(0x9a99a3),
        .string = Color.hex(0x4e8a3e),
        .number = Color.hex(0xb5652a),
        .keyword = Color.hex(0x9b4dab),
        .type = Color.hex(0x2b7a87),
        .call = Color.hex(0x3c6fc4),
        .key = Color.hex(0x2b7a87),
        .tag = Color.hex(0xc0492f),
        .attr = Color.hex(0x2b7a87),
        .heading = Color.hex(0x2f5fb3),
        .link = Color.hex(0x3c6fc4),
        .code = Color.hex(0x4e8a3e),
        .emphasis = Color.hex(0x9b4dab),
        .punct = Color.hex(0xb5652a),
        .variable = Color.hex(0xc0492f),
        .added = Color.hex(0x4e8a3e),
        .removed = Color.hex(0xc0392b),
    },
    .settings = .{
        .sidebar_bg = Color.hex(0xfafafa),
        .selected = Color.hex(0xf0f0f0),
        .search_bg = Color.hex(0xeaebeb),
        .content_bg = Color.hex(0xf4f4f4),
        .group_bg = Color.hex(0xededed),
        .divider = Color.hex(0xe0e0e1),
        .control_bg = Color.hex(0xdbdbdb),
        .toggle_off = Color.hex(0xd4d4d4),
        .accent = Color.hex(0x3d6aa6),
        .title = Color.hex(0x252525),
        .label = Color.hex(0x34393f),
        .input_bg = Color.hex(0xfbfcfe),
        .input_border = Color.hex(0xd3d4d6),
    },
    .ansi = hexes(.{
        0x1f1f23, 0xc0392b, 0x3f8a36, 0x9c7414, 0x3c6fc4, 0x9b4dab, 0x2b7a87, 0x8a8994,
        0x76757f, 0xd9503f, 0x4e9a3e, 0xb5871c, 0x4b80d6, 0xb15fc4, 0x3a95a3, 0x52515a,
    }),
};

/// Cool slate dark palette (Antigravity / One Dark inspired).
pub const dark = Palette{
    .dark = true,
    .sidebar_bg = Color.hex(0x30343d),
    .sidebar_fg = Color.hex(0xd0d5df),
    .sidebar_accent = Color.hex(0x3b404c),
    .sidebar_border = Color.hex(0x3e4451),
    .background = Color.hex(0x282c34),
    .foreground = Color.hex(0xcbd1dc),
    .muted = Color.hex(0x7f848e),
    .border = Color.hex(0x3e4451),
    .primary = Color.hex(0x4f8cff),
    .selection = Color.hex(0x4f8cff).withAlpha(0.24),
    .tab_bg = Color.hex(0x3c414d),
    .tab_fg = Color.hex(0xe2e6ee),
    .tab_ring = Color.hex(0x484e5c),
    .current_line = Color.hex(0x2f343f).withAlpha(0.75),
    .scrollbar = Color.rgba(1, 1, 1, 0.16),
    .dim = Color.rgba(0, 0, 0, 0.45),
    .card_shadow = Color.rgba(0, 0, 0, 0.5),
    .syntax = .{
        .comment = Color.hex(0x7f848e),
        .string = Color.hex(0x98c379),
        .number = Color.hex(0xd19a66),
        .keyword = Color.hex(0xc678dd),
        .type = Color.hex(0xe5c07b),
        .call = Color.hex(0x61afef),
        .key = Color.hex(0x56b6c2),
        .tag = Color.hex(0xe06c75),
        .attr = Color.hex(0xd19a66),
        .heading = Color.hex(0xe06c75),
        .link = Color.hex(0x61afef),
        .code = Color.hex(0x98c379),
        .emphasis = Color.hex(0xc678dd),
        .punct = Color.hex(0xd19a66),
        .variable = Color.hex(0xe06c75),
        .added = Color.hex(0x98c379),
        .removed = Color.hex(0xe06c75),
    },
    .settings = .{
        .sidebar_bg = Color.hex(0x30343d),
        .selected = Color.hex(0x3b404c),
        .search_bg = Color.hex(0x363b46),
        .content_bg = Color.hex(0x282c34),
        .group_bg = Color.hex(0x30343d),
        .divider = Color.hex(0x3e4451),
        .control_bg = Color.hex(0x3b404c),
        .toggle_off = Color.hex(0x454b59),
        .accent = Color.hex(0x4f8cff),
        .title = Color.hex(0xe6eaf2),
        .label = Color.hex(0xcbd1dc),
        .input_bg = Color.hex(0x23272e),
        .input_border = Color.hex(0x454b59),
    },
    .ansi = hexes(.{
        0x3e4451, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xcbd1dc,
        0x636d83, 0xef828b, 0xaed492, 0xf0d195, 0x7bc0f7, 0xd492e8, 0x6ecad6, 0xffffff,
    }),
};

fn hexes(comptime values: [16]u32) [16]Color {
    var out: [16]Color = undefined;
    for (values, 0..) |v, i| out[i] = Color.hex(v);
    return out;
}

/// The palette in use.
pub var color: *const Palette = &light;

/// Tailwind's shadow-xs, as GPUI draws it.
pub const shadow_xs = gooey.ui.ShadowConfig{ .blur_radius = 2, .offset_y = 1, .color = Color.rgba(0, 0, 0, 0.05) };

pub const ui_font_size: f32 = 14;
pub const mono_font_size: f32 = 13;

pub const sidebar_width: f32 = 260;
pub const titlebar_height: f32 = 44;
pub const footer_height: f32 = 28;
pub const traffic_lights = .{ .x = 16, .y = 15 };
pub const inset: f32 = 8;
pub const radius: f32 = 8;
pub const radius_lg: f32 = 12;
pub const row_height: f32 = 28;
/// From the editor container's top edge to its first line.
pub const editor_top: f32 = 10;
pub const indent: f32 = 16;

/// Settings window sizes.
pub const settings = struct {
    pub const sidebar_width: f32 = 215;
    pub const text_size: u16 = 13;
};
