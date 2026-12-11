//! File kinds for the tree, quick open, and tabs: a duotone icon from
//! `icons.zig` and a color per type, plus whether the label is muted for
//! non-editable files (images, archives, lockfiles...).

const std = @import("std");
const Lucide = @import("gooey-components").Lucide;
const Color = @import("gooey").Color;
const icons = @import("icons.zig");

pub const Kind = struct {
    icon: icons.Icon,
    color: Color,
    /// Grey the label for non-code/binary files (images, lockfiles, archives...).
    dim: bool = false,
    /// Lowercase extensions (no dot) or exact file names.
    exts: []const []const u8 = &.{},
    names: []const []const u8 = &.{},
};

fn lang(icon: icons.Icon, hex: u32, exts: []const []const u8, names: []const []const u8) Kind {
    return .{ .icon = icon, .color = Color.hex(hex), .exts = exts, .names = names };
}

const kinds = [_]Kind{
    // Lockfiles first so `package-lock.json` / `pnpm-lock.yaml` match lock before json/yaml.
    .{
        .icon = icons.lang.lock,
        .color = Color.hex(0x8d8b97),
        .dim = true,
        .exts = &.{"lock"},
        .names = &.{ "package-lock.json", "Cargo.lock", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb" },
    },
    lang(icons.lang.zig, 0xf0a020, &.{ "zig", "zon" }, &.{}),
    lang(icons.lang.rust, 0xc6512b, &.{"rs"}, &.{}),
    lang(icons.lang.go, 0x00a5cf, &.{"go"}, &.{ "go.mod", "go.sum", "go.work" }),
    lang(icons.lang.python, 0x3776ab, &.{ "py", "pyi", "pyw" }, &.{}),
    lang(icons.lang.js, 0xd4a914, &.{ "js", "mjs", "cjs" }, &.{}),
    lang(icons.lang.ts, 0x3178c6, &.{ "ts", "mts", "cts" }, &.{}),
    lang(icons.lang.react, 0x149eca, &.{ "jsx", "tsx" }, &.{}),
    lang(icons.lang.vue, 0x41b883, &.{"vue"}, &.{}),
    lang(icons.lang.svelte, 0xff3e00, &.{"svelte"}, &.{}),
    lang(icons.lang.astro, 0xff5d01, &.{"astro"}, &.{}),
    lang(icons.lang.c, 0x5c6bc0, &.{ "c", "h" }, &.{}),
    lang(icons.lang.cpp, 0x00599c, &.{ "cc", "cpp", "cxx", "hh", "hpp", "hxx" }, &.{}),
    lang(icons.lang.swift, 0xf05138, &.{"swift"}, &.{}),
    lang(icons.lang.java, 0xe76f00, &.{"java"}, &.{}),
    lang(icons.lang.kotlin, 0x7f52ff, &.{ "kt", "kts" }, &.{}),
    lang(icons.lang.ruby, 0xcc342d, &.{ "rb", "erb" }, &.{ "Gemfile", "Rakefile" }),
    lang(icons.lang.php, 0x777bb4, &.{"php"}, &.{}),
    lang(icons.lang.lua, 0x4c52b8, &.{"lua"}, &.{}),
    lang(icons.lang.shell, 0x3e9f55, &.{ "sh", "bash", "zsh", "fish" }, &.{}),
    lang(icons.lang.html, 0xe34f26, &.{ "html", "htm" }, &.{}),
    lang(icons.lang.css, 0x1572b6, &.{ "css", "scss", "sass", "less" }, &.{}),
    lang(icons.lang.json, 0xb8901a, &.{ "json", "jsonc" }, &.{}),
    lang(icons.lang.yaml, 0xcb4b4b, &.{ "yaml", "yml" }, &.{}),
    lang(icons.lang.toml, 0x9c552c, &.{"toml"}, &.{}),
    lang(icons.lang.md, 0x4b6a88, &.{ "md", "markdown", "mdx" }, &.{}),
    lang(icons.lang.sql, 0x3b7bc0, &.{"sql"}, &.{}),
    lang(icons.lang.graphql, 0xe535ab, &.{ "graphql", "gql" }, &.{}),
    lang(icons.lang.proto, 0x4b8bbe, &.{"proto"}, &.{}),
    lang(icons.lang.nix, 0x5277c3, &.{"nix"}, &.{}),
    lang(icons.lang.docker, 0x2496ed, &.{"dockerfile"}, &.{ "Dockerfile", "compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml" }),
    lang(icons.lang.git, 0xf05032, &.{}, &.{ ".gitignore", ".gitattributes", ".gitmodules", ".gitkeep" }),
    lang(icons.lang.env, 0xd4a020, &.{"env"}, &.{ ".env", ".env.local", ".env.development", ".env.production", ".env.example" }),
    lang(icons.lang.makefile, 0x7e7b88, &.{"mk"}, &.{ "Makefile", "GNUmakefile", "CMakeLists.txt" }),
    lang(icons.lang.txt, 0x7b6fd6, &.{ "txt", "rst" }, &.{}),
    .{ .icon = icons.file_code, .color = Color.hex(0x5b84c0), .exts = &.{ "cs", "m", "mm", "xml", "plist" } },
    .{ .icon = icons.git_diff, .color = Color.hex(0x5c9a6c), .exts = &.{ "patch", "diff" } },
    .{ .icon = icons.file, .color = Color.hex(0xb38f3c), .names = &.{ "LICENSE", "LICENSE.txt", "LICENSE.md", "OFL.txt", "COPYING", "NOTICE" } },
    .{ .icon = icons.file, .color = Color.hex(0x8a8794), .exts = &.{ "ini", "conf", "cfg", "csv", "tsv" } },
    .{ .icon = icons.lang.image, .color = Color.hex(0xb0699a), .dim = true, .exts = &.{ "png", "jpg", "jpeg", "gif", "webp", "bmp", "svg", "ico", "icns" } },
    .{ .icon = icons.Icon.simple(Lucide.file_archive), .color = Color.hex(0x9a7a5a), .dim = true, .exts = &.{ "zip", "tar", "gz", "xz", "zst", "7z", "jar" } },
    .{ .icon = icons.Icon.simple(Lucide.file_type), .color = Color.hex(0x8a7fb8), .dim = true, .exts = &.{ "ttf", "otf", "woff", "woff2" } },
    .{ .icon = icons.Icon.simple(Lucide.file_music), .color = Color.hex(0x8a7fb8), .dim = true, .exts = &.{ "mp3", "wav", "flac", "ogg", "m4a" } },
    .{ .icon = icons.Icon.simple(Lucide.file_video_camera), .color = Color.hex(0x8a7fb8), .dim = true, .exts = &.{ "mp4", "mov", "mkv", "webm" } },
};

/// Any other file: plain custom file icon in the tree's muted color.
pub const default = Kind{ .icon = icons.file, .color = Color.hex(0x76757f) };

pub fn of(name: []const u8) Kind {
    for (kinds) |k| for (k.names) |n| if (std.mem.eql(u8, n, name)) return k;
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return default;
    const ext = name[dot + 1 ..];
    for (kinds) |k| for (k.exts) |e| if (std.ascii.eqlIgnoreCase(e, ext)) return k;
    return default;
}

test "kinds" {
    try std.testing.expectEqual(icons.lang.zig.layers.ptr, of("main.zig").icon.layers.ptr);
    try std.testing.expectEqual(icons.lang.ts.layers.ptr, of("api.D.TS").icon.layers.ptr);
    try std.testing.expectEqual(icons.lang.git.layers.ptr, of(".gitignore").icon.layers.ptr);
    try std.testing.expectEqual(icons.lang.docker.layers.ptr, of("Dockerfile").icon.layers.ptr);
    try std.testing.expectEqual(icons.lang.go.layers.ptr, of("go.mod").icon.layers.ptr);
    try std.testing.expectEqual(icons.lang.svelte.layers.ptr, of("App.svelte").icon.layers.ptr);
    try std.testing.expectEqual(icons.lang.lock.layers.ptr, of("package-lock.json").icon.layers.ptr);
    try std.testing.expect(of("logo.PNG").dim);
    try std.testing.expectEqual(icons.lang.image.layers.ptr, of("logo.png").icon.layers.ptr);
    try std.testing.expectEqual(default.icon.layers.ptr, of("README").icon.layers.ptr);
    try std.testing.expectEqual(default.icon.layers.ptr, of("archive.unknown").icon.layers.ptr);
}
