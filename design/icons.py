#!/usr/bin/env python3
"""Generate src/ui/icons.zig from macos-editor-icons/**/*.svg."""

import glob
import math
import os
import re
import sys
import xml.etree.ElementTree as ET

KAPPA = 0.552284749831


def fmt(v: float) -> str:
    s = f"{v:.3f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


def rot_pt(x: float, y: float, deg: float, rcx: float, rcy: float):
    if abs(deg) < 1e-6:
        return x, y
    rad = math.radians(deg)
    c, s = math.cos(rad), math.sin(rad)
    dx, dy = x - rcx, y - rcy
    return rcx + dx * c - dy * s, rcy + dx * s + dy * c


def ellipse_to_path(cx: float, cy: float, rx: float, ry: float, transform: str = "") -> str:
    deg, rcx, rcy = 0.0, cx, cy
    if transform:
        m = re.match(r"rotate\(\s*([-\d.]+)(?:\s+([-\d.]+)\s+([-\d.]+))?\s*\)", transform.strip())
        if m:
            deg = float(m.group(1))
            if m.group(2) is not None and m.group(3) is not None:
                rcx, rcy = float(m.group(2)), float(m.group(3))

    kx, ky = rx * KAPPA, ry * KAPPA
    pts = [
        (cx, cy - ry),
        # top -> right
        (cx + kx, cy - ry), (cx + rx, cy - ky), (cx + rx, cy),
        # right -> bottom
        (cx + rx, cy + ky), (cx + kx, cy + ry), (cx, cy + ry),
        # bottom -> left
        (cx - kx, cy + ry), (cx - rx, cy + ky), (cx - rx, cy),
        # left -> top
        (cx - rx, cy - ky), (cx - kx, cy - ry), (cx, cy - ry),
    ]
    rpts = [rot_pt(x, y, deg, rcx, rcy) for x, y in pts]
    parts = [f"M{fmt(rpts[0][0])} {fmt(rpts[0][1])}"]
    for i in range(0, 12, 3):
        c1, c2, end = rpts[1 + i], rpts[2 + i], rpts[3 + i]
        parts.append(
            f"C{fmt(c1[0])} {fmt(c1[1])} {fmt(c2[0])} {fmt(c2[1])} {fmt(end[0])} {fmt(end[1])}"
        )
    parts.append("Z")
    return "".join(parts)


def rect_to_path(x: float, y: float, w: float, h: float, rx: float = 0.0, ry: float = 0.0) -> str:
    rx = min(rx, w / 2.0)
    ry = min(ry if ry > 0 else rx, h / 2.0)
    if rx <= 1e-6 and ry <= 1e-6:
        return f"M{fmt(x)} {fmt(y)}H{fmt(x + w)}V{fmt(y + h)}H{fmt(x)}Z"
    kx, ky = rx * KAPPA, ry * KAPPA
    x0, x1 = x, x + w
    y0, y1 = y, y + h
    parts = [
        f"M{fmt(x0 + rx)} {fmt(y0)}",
        f"H{fmt(x1 - rx)}",
        f"C{fmt(x1 - rx + kx)} {fmt(y0)} {fmt(x1)} {fmt(y0 + ry - ky)} {fmt(x1)} {fmt(y0 + ry)}",
        f"V{fmt(y1 - ry)}",
        f"C{fmt(x1)} {fmt(y1 - ry + ky)} {fmt(x1 - rx + kx)} {fmt(y1)} {fmt(x1 - rx)} {fmt(y1)}",
        f"H{fmt(x0 + rx)}",
        f"C{fmt(x0 + rx - kx)} {fmt(y1)} {fmt(x0)} {fmt(y1 - ry + ky)} {fmt(x0)} {fmt(y1 - ry)}",
        f"V{fmt(y0 + ry)}",
        f"C{fmt(x0)} {fmt(y0 + ry - ky)} {fmt(x0 + rx - kx)} {fmt(y0)} {fmt(x0 + rx)} {fmt(y0)}Z",
    ]
    return "".join(parts)


def parse_svg(svg_path: str):
    """Parse an SVG file into ordered (fill, alpha, path_d) layers."""
    root = ET.parse(svg_path).getroot()
    # Merge consecutive elements sharing the same (fill, alpha) to keep layer count minimal
    # while preserving exact paint order and exact duotone opacities.
    layers = []
    for el in root.iter():
        tag = el.tag.split("}")[-1]
        if tag == "svg":
            continue
        if tag == "path":
            d = el.attrib.get("d", "").strip()
        elif tag == "circle":
            cx = float(el.attrib["cx"])
            cy = float(el.attrib["cy"])
            r = float(el.attrib["r"])
            d = ellipse_to_path(cx, cy, r, r, el.attrib.get("transform", ""))
        elif tag == "ellipse":
            cx = float(el.attrib["cx"])
            cy = float(el.attrib["cy"])
            rx = float(el.attrib["rx"])
            ry = float(el.attrib["ry"])
            d = ellipse_to_path(cx, cy, rx, ry, el.attrib.get("transform", ""))
        elif tag == "rect":
            x = float(el.attrib.get("x", "0"))
            y = float(el.attrib.get("y", "0"))
            w = float(el.attrib["width"])
            h = float(el.attrib["height"])
            rx = float(el.attrib.get("rx", el.attrib.get("ry", "0")))
            ry = float(el.attrib.get("ry", el.attrib.get("rx", "0")))
            d = rect_to_path(x, y, w, h, rx, ry)
        else:
            raise ValueError(f"Unsupported SVG tag <{tag}> in {svg_path}")

        if not d:
            continue

        alpha = float(el.attrib.get("opacity", "1.0"))
        has_fill = el.attrib.get("fill") == "currentColor"
        has_stroke = el.attrib.get("stroke") == "currentColor"

        ops = []
        if has_fill:
            ops.append(True)
        if has_stroke:
            ops.append(False)

        for is_fill in ops:
            if layers and layers[-1][0] == is_fill and abs(layers[-1][1] - alpha) < 1e-4:
                layers[-1][2].append(d)
            else:
                layers.append([is_fill, alpha, [d]])

    return [(is_fill, alpha, " ".join(ds)) for is_fill, alpha, ds in layers]


def zig_ident(stem: str) -> str:
    name = stem.replace("-", "_")
    if name in ("type", "error", "return", "switch", "const", "var", "fn", "pub", "enum", "struct"):
        return f'@"{name}"'
    return name


def emit_icon(name: str, layers, indent: str = "") -> str:
    lines = [f"{indent}pub const {name} = Icon{{ .layers = &.{{"]
    for is_fill, alpha, d in layers:
        escaped = d.replace("\\", "\\\\").replace('"', '\\"')
        fill_str = ", .fill = true" if is_fill else ""
        alpha_str = f", .alpha = {fmt(alpha)}" if abs(alpha - 1.0) > 1e-4 else ""
        lines.append(f'{indent}    .{{ .path = "{escaped}"{fill_str}{alpha_str} }},')
    lines.append(f"{indent}}} }};")
    return "\n".join(lines)


def main():
    src_dir = sys.argv[1] if len(sys.argv) > 1 else "macos-editor-icons"
    out_path = sys.argv[2] if len(sys.argv) > 2 else "src/ui/icons.zig"

    ui_svgs = sorted(glob.glob(os.path.join(src_dir, "*.svg")))
    lang_svgs = sorted(glob.glob(os.path.join(src_dir, "languages", "*.svg")))
    vim_svgs = sorted(glob.glob(os.path.join(src_dir, "vim", "*.svg")))
    comp_svgs = sorted(glob.glob(os.path.join(src_dir, "completion", "*.svg")))

    out = [
        "//! Custom 24x24 duotone icon set generated from `macos-editor-icons/`.",
        "//! Regenerate with: `python3 design/icons.py macos-editor-icons src/ui/icons.zig`",
        "",
        "pub const Layer = struct {",
        "    path: []const u8,",
        "    fill: bool = false,",
        "    alpha: f32 = 1.0,",
        "};",
        "",
        "pub const Icon = struct {",
        "    layers: []const Layer,",
        "    /// Authored stroke width divided by the 24-unit viewBox (1.35 / 24 for the custom set).",
        "    stroke_ratio: f32 = 1.35 / 24.0,",
        "",
        "    pub fn isEmpty(self: Icon) bool {",
        "        return self.layers.len == 0;",
        "    }",
        "",
        "    /// Wrap a single stroke-only 24x24 SVG path (e.g. a Lucide fallback glyph).",
        "    pub fn simple(comptime path: []const u8) Icon {",
        "        return .{",
        "            .layers = &.{.{ .path = path }},",
        "            .stroke_ratio = 1.65 / 24.0,",
        "        };",
        "    }",
        "};",
        "",
        "pub const empty = Icon{ .layers = &.{} };",
        "",
    ]

    for svg in ui_svgs:
        stem = os.path.splitext(os.path.basename(svg))[0]
        layers = parse_svg(svg)
        out.append(emit_icon(zig_ident(stem), layers))

    out.append("")
    out.append("pub const lang = struct {")
    for svg in lang_svgs:
        stem = os.path.splitext(os.path.basename(svg))[0]
        layers = parse_svg(svg)
        out.append(emit_icon(zig_ident(stem), layers, indent="    "))
    out.append("};")

    out.append("")
    out.append("pub const vim = struct {")
    for svg in vim_svgs:
        stem = os.path.splitext(os.path.basename(svg))[0]
        name = stem[4:] if stem.startswith("vim-") else "logo"
        layers = parse_svg(svg)
        out.append(emit_icon(zig_ident(name), layers, indent="    "))
    out.append("};")
    out.append("")
    out.append("pub const completion = struct {")
    for svg in comp_svgs:
        stem = os.path.splitext(os.path.basename(svg))[0]
        layers = parse_svg(svg)
        out.append(emit_icon(zig_ident(stem), layers, indent="    "))
    out.append("};")
    out.append("")

    with open(out_path, "w", encoding="utf-8") as f:
        f.write("\n".join(out))
    print(f"Generated {out_path}: {len(ui_svgs)} UI + {len(lang_svgs)} language + {len(vim_svgs)} vim + {len(comp_svgs)} completion icons")


if __name__ == "__main__":
    main()
