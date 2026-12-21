//! The editor's font, weight and size: JetBrains Mono Nerd Font (embedded) by
//! default, or SF Mono or Menlo. ⌘+ / ⌘− step the size, ⌘0 resets it; all are
//! saved as settings.

const std = @import("std");
const gooey = @import("gooey");
const assets = @import("assets");
const theme = @import("../theme.zig");
const FontWeight = @import("../settings/settings.zig").Settings.FontWeight;

const TextSystem = gooey.text.TextSystem;

pub const ZoomIn = struct {};
pub const ZoomOut = struct {};
pub const ZoomReset = struct {};

pub const min_size: f32 = 8;
pub const max_size: f32 = 32;

pub const weights = std.enums.values(FontWeight);

pub const weight_names = [_][:0]const u8{
    "Thin",
    "Extra Light",
    "Light",
    "Regular",
    "Medium",
    "SemiBold",
    "Bold",
    "Extra Bold",
};

comptime {
    if (weight_names.len != weights.len) @compileError("weight_names must match Settings.FontWeight");
}

pub fn weightLabel(w: FontWeight) [:0]const u8 {
    return weight_names[@intFromEnum(w)];
}

pub const Family = struct {
    name: [:0]const u8,
    /// Font file bytes, for an embedded Regular face fallback.
    data: ?[]const u8 = null,
    /// PostScript name per `FontWeight` (indexed by `@intFromEnum(weight)`).
    faces: [weights.len][]const u8,
};

pub const families = [_]Family{
    .{
        .name = "JetBrains Mono Nerd Font",
        .data = assets.jetbrains_mono_nerd,
        .faces = .{
            "JetBrainsMonoNFM-Thin",
            "JetBrainsMonoNFM-ExtraLight",
            "JetBrainsMonoNFM-Light",
            "JetBrainsMonoNFM-Regular",
            "JetBrainsMonoNFM-Medium",
            "JetBrainsMonoNFM-SemiBold",
            "JetBrainsMonoNFM-Bold",
            "JetBrainsMonoNFM-ExtraBold",
        },
    },
    // SF Mono isn't installed by name; macOS exposes Light..Heavy via the system monospaced face.
    .{
        .name = "SF Mono",
        .faces = .{
            ".AppleSystemUIFontMonospaced-Light",
            ".AppleSystemUIFontMonospaced-Light",
            ".AppleSystemUIFontMonospaced-Light",
            ".AppleSystemUIFontMonospaced-Regular",
            ".AppleSystemUIFontMonospaced-Medium",
            ".AppleSystemUIFontMonospaced-Semibold",
            ".AppleSystemUIFontMonospaced-Bold",
            ".AppleSystemUIFontMonospaced-Heavy",
        },
    },
    // Menlo ships with Regular and Bold only.
    .{
        .name = "Menlo",
        .faces = .{
            "Menlo-Regular",
            "Menlo-Regular",
            "Menlo-Regular",
            "Menlo-Regular",
            "Menlo-Regular",
            "Menlo-Bold",
            "Menlo-Bold",
            "Menlo-Bold",
        },
    },
};

pub const family_names = blk: {
    var names: [families.len][:0]const u8 = undefined;
    for (families, 0..) |f, i| names[i] = f.name;
    break :blk names;
};

/// The family's index; the default for an unknown name.
pub fn indexOf(name: []const u8) usize {
    for (families, 0..) |f, i| if (std.mem.eql(u8, f.name, name)) return i;
    return 0;
}

/// The editor face's line height at its loaded size.
pub fn lineHeight(text_system: *TextSystem) f32 {
    text_system.useFont(TextSystem.font_id_mono);
    defer text_system.useFont(0);
    return if (text_system.getMetrics()) |m| m.line_height else 0;
}

/// The width of a cell (one column) of the editor face at its loaded size.
pub fn cellWidth(text_system: *TextSystem) f32 {
    text_system.useFont(TextSystem.font_id_mono);
    defer text_system.useFont(0);
    return text_system.measureText("M") catch 8;
}

/// Loads `family` at `weight` and `size` (clamped) as the editor face, falling
/// back to the family's Regular face or embedded JetBrains Mono; returns the
/// size used.
pub fn load(text_system: *TextSystem, family: []const u8, weight: FontWeight, size: f32) f32 {
    const clamped = @min(max_size, @max(min_size, size));
    const f = families[indexOf(family)];
    if (weight == .regular) {
        if (f.data) |data| {
            text_system.loadExtraFontData(TextSystem.font_id_mono, data, clamped) catch return theme.mono_font_size;
            return clamped;
        }
    }
    const face_name = f.faces[@intFromEnum(weight)];
    text_system.loadExtraFontExact(TextSystem.font_id_mono, face_name, clamped) catch {
        if (f.data) |data| {
            text_system.loadExtraFontData(TextSystem.font_id_mono, data, clamped) catch return theme.mono_font_size;
            return clamped;
        }
        text_system.loadExtraFontExact(TextSystem.font_id_mono, f.faces[@intFromEnum(FontWeight.regular)], clamped) catch
            text_system.loadExtraFontData(TextSystem.font_id_mono, assets.jetbrains_mono_nerd, clamped) catch return theme.mono_font_size;
    };
    return clamped;
}

test "exact PostScript font loading rejects missing faces and loads real weights" {
    var ts = try TextSystem.init(std.testing.allocator, std.testing.io);
    defer ts.deinit();

    try std.testing.expectError(error.FontNotFound, ts.loadExtraFontExact(TextSystem.font_id_mono, "NoSuchFont-Light", 13));
    try ts.loadExtraFontExact(TextSystem.font_id_mono, ".AppleSystemUIFontMonospaced-Light", 13);
    try ts.loadExtraFontExact(TextSystem.font_id_mono, "Menlo-Bold", 13);

    try std.testing.expectEqual(@as(f32, 13), load(&ts, "JetBrains Mono Nerd Font", .light, 13));
    try std.testing.expectEqual(@as(f32, 14), load(&ts, "SF Mono", .light, 14));
    try std.testing.expectEqual(@as(f32, 15), load(&ts, "Menlo", .bold, 15));
    try std.testing.expect(lineHeight(&ts) > 0);
}
