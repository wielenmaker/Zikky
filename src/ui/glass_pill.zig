//! A macOS Liquid Glass capsule surface modeled from native macOS 26+
//! `NSGlassEffectView` / `.glassEffect(.regular, in: .capsule)` optics:
//!   - whisper-soft dual-layer elevation shadow (offset downward, clean top edge)
//!   - crisp directional outer hairline contour (strongest on curved side caps)
//!   - analytical SDF opaque-composited glass body (prevents shadow bleed-through)
//!   - curved inner optical meniscus along top & bottom lens walls
//!   - razor-sharp directional Fresnel specular rim with subtle TL/BR sheen

const std = @import("std");
const gooey = @import("gooey");
const theme = @import("../theme.zig");

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const PathMesh = gooey.scene.PathMesh;
const PathInstance = gooey.scene.PathInstance;

/// 32 segments per 180° semicircle (~0.018pt max sagitta error on a 15pt cap).
/// 4 concentric rings = 4 * 66 = 264 verts (<= 512), 3 * 66 * 6 = 1188 indices (<= 1530).
const arc_steps: usize = 32;
const ring_points: usize = 2 * (arc_steps + 1);

pub fn Element(comptime Children: type) type {
    return struct {
        on_click: ?ui.HandlerRef = null,
        props: ui.Box,
        children: Children,

        pub fn render(self: @This(), cx: *Cx) void {
            const id = cx.idFor(null);
            const hovered = cx.window().isHoveredOrDescendant(id.id);
            const dark = theme.color.dark;
            const radius = self.props.corner_radius;

            // Grounded downward shadow without smudging above the top specular rim.
            const ambient: ui.ShadowConfig = if (dark)
                .{ .blur_radius = 8, .offset_y = 3.5, .color = Color.rgba(0, 0, 0, 0.22) }
            else
                .{ .blur_radius = 7, .offset_y = 3.5, .color = Color.rgba(0, 0, 0, 0.028) };

            const contact: ui.ShadowConfig = if (dark)
                .{ .blur_radius = 2.0, .offset_y = 1.2, .color = Color.rgba(0, 0, 0, 0.16) }
            else
                .{ .blur_radius = 1.8, .offset_y = 1.0, .color = Color.rgba(0, 0, 0, 0.022) };

            var pill_props = self.props;
            pill_props.background = Color.transparent;
            pill_props.shadow = null;
            pill_props.on_click_handler = self.on_click;

            cx.render(ui.box(.{
                .corner_radius = radius,
                .shadow = ambient,
            }, .{ui.box(.{
                .corner_radius = radius,
                .shadow = contact,
            }, .{CanvasBox(Children){
                .id = id,
                .hovered = hovered,
                .props = pill_props,
                .children = self.children,
            }})}));
        }
    };
}

fn CanvasBox(comptime Children: type) type {
    return struct {
        id: gooey.layout.LayoutId,
        hovered: bool,
        props: ui.Box,
        children: Children,

        pub fn render(self: @This(), cx: *Cx) void {
            const b = cx.builder();
            const scale: f32 = if (b.window) |g| g.scale_factor else 1.0;
            b.registerPendingCanvas(.{
                .layout_id = self.id.id,
                .paint = if (self.hovered) paintHover else paintRest,
                .scale = scale,
            });
            b.boxWithLayoutIdCanvas(self.id, self.props, self.children);
        }
    };
}

pub fn box(on_click: ?ui.HandlerRef, props: ui.Box, children: anytype) Element(@TypeOf(children)) {
    return .{ .on_click = on_click, .props = props, .children = children };
}

fn paintRest(ctx: *ui.DrawContext) void {
    paint(ctx, false);
}

fn paintHover(ctx: *ui.DrawContext) void {
    paint(ctx, true);
}

const Sample = struct {
    cx: f32,
    nx: f32,
    ny: f32,
};

fn capsuleSample(i: usize, cx_l: f32, cx_r: f32) Sample {
    const half_pi = std.math.pi * 0.5;
    if (i <= arc_steps) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(arc_steps));
        const a = -half_pi + std.math.pi * t;
        return .{ .cx = cx_r, .nx = @cos(a), .ny = @sin(a) };
    } else {
        const j = i - (arc_steps + 1);
        const t = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(arc_steps));
        const a = half_pi + std.math.pi * t;
        return .{ .cx = cx_l, .nx = @cos(a), .ny = @sin(a) };
    }
}

/// Apple Liquid Glass directional Fresnel angular profile:
/// strong razor-sharp gleam along top & bottom straight walls (`|ny| = 1`),
/// subtle TL/BR diagonal specular catchlight (`nx * ny > 0`), and clean
/// specular-free left & right equators (`|ny| = 0`).
fn fresnelAngle(nx: f32, ny: f32) f32 {
    const abs_ny = @abs(ny);
    const vert = std.math.pow(f32, abs_ny, 5.2);
    const diag_raw = @max(@as(f32, 0.0), 2.0 * nx * ny);
    const diag = 0.15 * std.math.pow(f32, diag_raw, 1.3);
    return @min(@as(f32, 1.0), vert + diag);
}

/// Tight curved inner lens meniscus profile along top & bottom straight walls,
/// tapering cleanly around the rounded shoulders so the curved caps stay crisp.
fn meniscusAngleDark(nx: f32, ny: f32) f32 {
    _ = nx;
    return std.math.pow(f32, @abs(ny), 3.4);
}

fn meniscusAngleLight(nx: f32, ny: f32) f32 {
    const abs_ny = @abs(ny);
    const vert = std.math.pow(f32, abs_ny, 2.6);
    const diag_raw = @max(@as(f32, 0.0), 2.0 * nx * ny);
    return @min(@as(f32, 1.0), vert + 0.08 * diag_raw);
}

/// Dark mode outer hairline seam: crisp dark edge separation on the curved
/// left/right caps (`|nx| -> 1`), tapering smoothly to 0 on top & bottom so
/// the bright top/bottom rims sit cleanly against the titlebar.
fn outerRimAngleDark(nx: f32, ny: f32) f32 {
    _ = ny;
    return std.math.pow(f32, @abs(nx), 2.4);
}

/// Light mode outer glass hairline: crisp cool-silver edge on left/right caps
/// (`~#c1c0bf` on `#f4f3f1`), whispering down to `~#e5e4e3` on top/bottom edges.
fn outerRimAngleLight(nx: f32, ny: f32) f32 {
    _ = nx;
    const side = 1.0 - std.math.pow(f32, @abs(ny), 1.8);
    return 0.34 + 0.66 * side;
}

/// Mix two opaque colors linearly (`t = 0` -> `a`, `t = 1` -> `b`).
fn mixColor(a: Color, b: Color, t: f32) Color {
    return Color.rgba(
        a.r + (b.r - a.r) * t,
        a.g + (b.g - a.g) * t,
        a.b + (b.b - a.b) * t,
        1.0,
    );
}

noinline fn paint(ctx: *ui.DrawContext, comptime hovered: bool) void {
    const w = ctx.width();
    const h = ctx.height();
    if (w < 4 or h < 4) return;

    const r = @min(w, h) * 0.5;
    const dark = theme.color.dark;

    if (dark) {
        const hover_body: f32 = if (hovered) 0.03 else 0.0;
        const hover_rim: f32 = if (hovered) 0.04 else 0.0;

        // 1. Crisp 0.5pt outer dark contour on the curved left/right caps.
        emitDirectionalBand(
            ctx,
            w,
            h,
            &.{ 0.5, 0.0 },
            &.{ 1.0, 1.0 },
            outerRimAngleDark,
            Color.rgba(0.0, 0.0, 0.0, 0.0),
            Color.rgba(0.0, 0.0, 0.0, 0.78),
        );

        // 2. Calm, crystal-clear smoked glass body (opaque-composited against
        //    `sidebar_bg` so the drop shadow never muddies the pill interior).
        const body = mixColor(theme.color.sidebar_bg, Color.rgba(0.95, 0.95, 1.0, 1.0), 0.137 + hover_body);
        ctx.fillRoundedRect(0, 0, w, h, r, body);

        // 3. Tight curved optical inner meniscus along top & bottom walls (6pt falloff).
        emitDirectionalBand(
            ctx,
            w,
            h,
            &.{ 0.0, -1.0, -2.6, -6.0 },
            &.{ 1.0, 0.72, 0.28, 0.0 },
            meniscusAngleDark,
            Color.rgba(1.0, 1.0, 1.0, 0.0),
            Color.rgba(0.98, 0.98, 1.0, 0.088 + hover_body * 0.35),
        );

        // 4. Signature razor-sharp directional Fresnel specular rim (0..1.1pt inward).
        emitDirectionalBand(
            ctx,
            w,
            h,
            &.{ 0.0, -0.45, -1.1 },
            &.{ 1.0, 0.56, 0.0 },
            fresnelAngle,
            Color.rgba(1.0, 1.0, 1.0, 0.0),
            Color.rgba(0.98, 0.98, 1.0, 0.355 + hover_rim),
        );
    } else {
        const hover_body: f32 = if (hovered) 0.16 else 0.0;

        // 1. Crisp 0.5pt outer glass hairline: clear silver edge on left/right caps,
        //    whisper-soft hairline along top & bottom rims.
        emitDirectionalBand(
            ctx,
            w,
            h,
            &.{ 0.5, 0.0 },
            &.{ 1.0, 1.0 },
            outerRimAngleLight,
            Color.rgba(0.0, 0.0, 0.0, 0.0),
            Color.rgba(0.0, 0.0, 0.0, 0.22),
        );

        // 2. Airy crystal-clear glass body (opaque-composited against `sidebar_bg`
        //    so the drop shadow underneath stays outside the glass interior).
        const body = mixColor(theme.color.sidebar_bg, Color.rgba(1.0, 1.0, 1.0, 1.0), 0.10 + hover_body);
        ctx.fillRoundedRect(0, 0, w, h, r, body);

        // 3. Subtle optical transmission gradient (clear upper-center, gentle
        //    luminous warmth across the lower interior matching native Light Glass).
        var trans = ui.LinearGradient.init(0, 0, 0, h);
        _ = trans
            .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.22))
            .addStopColor(0.28, Color.rgba(1.0, 1.0, 1.0, 0.00))
            .addStopColor(0.55, Color.rgba(1.0, 1.0, 1.0, 0.18))
            .addStopColor(0.82, Color.rgba(1.0, 1.0, 1.0, 0.36))
            .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.45));
        fillPillLinear(ctx, w, h, &trans);

        // 4. Luminous pure-white inner optical meniscus along top & bottom walls (6pt falloff).
        emitDirectionalBand(
            ctx,
            w,
            h,
            &.{ 0.0, -1.5, -3.5, -6.5 },
            &.{ 1.0, 0.72, 0.30, 0.0 },
            meniscusAngleLight,
            Color.rgba(1.0, 1.0, 1.0, 0.0),
            Color.rgba(1.0, 1.0, 1.0, 0.85),
        );

        // 5. Razor-sharp pure-white directional Fresnel catchlight rim (0..1.7pt inward).
        emitDirectionalBand(
            ctx,
            w,
            h,
            &.{ 0.0, -0.85, -1.75 },
            &.{ 1.0, 0.96, 0.0 },
            fresnelAngle,
            Color.rgba(1.0, 1.0, 1.0, 0.0),
            Color.rgba(1.0, 1.0, 1.0, 1.0),
        );
    }
}

/// Emits a multi-ring concentric capsule band whose per-vertex intensity
/// `u = ring_weights[k] * angleFn(nx, ny)` is smoothly interpolated across GPU
/// triangles and mapped linearly from `zero_color` (u=0) to `peak_color` (u=1).
noinline fn emitDirectionalBand(
    ctx: *ui.DrawContext,
    w: f32,
    h: f32,
    comptime drs: []const f32,
    comptime weights: []const f32,
    comptime angleFn: fn (f32, f32) f32,
    zero_color: Color,
    peak_color: Color,
) void {
    comptime std.debug.assert(drs.len == weights.len and drs.len >= 2);
    comptime std.debug.assert(drs.len * ring_points <= 512);
    comptime std.debug.assert((drs.len - 1) * ring_points * 6 <= 1530);

    const r = @min(w, h) * 0.5;
    const cx_l = r;
    const cx_r = w - r;
    const cy = h * 0.5;

    var mesh = PathMesh.init();
    mesh.bounds = gooey.scene.Bounds.init(-1, -1, w + 2, h + 2);

    inline for (drs, weights) |dr, weight| {
        const rad = @max(@as(f32, 0.0), r + dr);
        for (0..ring_points) |i| {
            const s = capsuleSample(i, cx_l, cx_r);
            const u = std.math.clamp(weight * angleFn(s.nx, s.ny), 0.0, 1.0);
            mesh.vertices.appendAssumeCapacity(.{
                .x = s.cx + s.nx * rad,
                .y = cy + s.ny * rad,
                .u = u,
                .v = 0.0,
            });
        }
    }

    const rp: u32 = @intCast(ring_points);
    inline for (0..drs.len - 1) |k| {
        const base0: u32 = @intCast(k * ring_points);
        const base1: u32 = base0 + rp;
        for (0..ring_points) |i| {
            const curr: u32 = @intCast(i);
            const next: u32 = @intCast((i + 1) % ring_points);
            mesh.indices.appendAssumeCapacity(base0 + curr);
            mesh.indices.appendAssumeCapacity(base0 + next);
            mesh.indices.appendAssumeCapacity(base1 + next);
            mesh.indices.appendAssumeCapacity(base0 + curr);
            mesh.indices.appendAssumeCapacity(base1 + next);
            mesh.indices.appendAssumeCapacity(base1 + curr);
        }
    }

    var grad = ui.LinearGradient.init(0, 0, 1, 0);
    _ = grad.addStopColor(0.0, zero_color).addStopColor(1.0, peak_color);
    emitUvGradient(ctx, &mesh, &grad);
}

noinline fn fillPillLinear(
    ctx: *ui.DrawContext,
    w: f32,
    h: f32,
    grad: *const ui.LinearGradient,
) void {
    const r = @min(w, h) * 0.5;
    const cx_l = r;
    const cx_r = w - r;
    const cy = h * 0.5;

    var mesh = PathMesh.init();
    mesh.bounds = gooey.scene.Bounds.init(0, 0, w, h);

    mesh.vertices.appendAssumeCapacity(.{ .x = w * 0.5, .y = cy, .u = 0.5, .v = 0.5 });
    for (0..ring_points) |i| {
        const s = capsuleSample(i, cx_l, cx_r);
        const px = s.cx + s.nx * r;
        const py = cy + s.ny * r;
        mesh.vertices.appendAssumeCapacity(.{
            .x = px,
            .y = py,
            .u = px / w,
            .v = py / h,
        });
    }
    for (0..ring_points) |i| {
        const curr: u32 = @intCast(1 + i);
        const next: u32 = @intCast(1 + ((i + 1) % ring_points));
        mesh.indices.appendAssumeCapacity(0);
        mesh.indices.appendAssumeCapacity(curr);
        mesh.indices.appendAssumeCapacity(next);
    }

    const start_u = grad.start_x / w;
    const start_v = grad.start_y / h;
    const end_u = grad.end_x / w;
    const end_v = grad.end_y / h;
    emitMesh(ctx, &mesh, grad, start_u, start_v, end_u, end_v);
}

fn emitUvGradient(
    ctx: *ui.DrawContext,
    mesh: *const PathMesh,
    grad: *const ui.LinearGradient,
) void {
    // Map `in.uv.x` directly onto gradient parameter `t in [0, 1]`.
    emitMesh(ctx, mesh, grad, 0.0, 0.0, 1.0, 0.0);
}

fn emitMesh(
    ctx: *ui.DrawContext,
    mesh: *const PathMesh,
    grad: *const ui.LinearGradient,
    start_u: f32,
    start_v: f32,
    end_u: f32,
    end_v: f32,
) void {
    const mesh_ref = ctx.scene.mesh_pool.allocateFrame(mesh.*) catch return;
    var instance = PathInstance.initWithBufferRanges(
        mesh_ref,
        ctx.bounds.origin.x,
        ctx.bounds.origin.y,
        gooey.scene.Hsla.black,
        0,
        0,
        @intCast(mesh.indices.len),
    );
    instance = instance.withLinearGradient(start_u, start_v, end_u, end_v, grad.stop_count);

    if (ctx.base_order != 0) {
        ctx.scene.insertPathWithLinearGradientOrdered(instance, grad.*, ctx.current_order, ctx.clip_bounds) catch {};
        ctx.current_order += 1;
    } else {
        ctx.scene.insertPathWithLinearGradient(instance, grad.*) catch {};
    }
}

test "liquid glass directional Fresnel and outer rim optics" {
    const inv_sqrt2: f32 = std.math.sqrt1_2;

    // Specular rim peaks at top and bottom walls and vanishes at left/right equators.
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), fresnelAngle(0, -1), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), fresnelAngle(0, 1), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), fresnelAngle(-1, 0), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), fresnelAngle(1, 0), 1e-4);

    // Top-left (-135°) and bottom-right (+45°) carry subtle diagonal sheen above TR/BL.
    const tl = fresnelAngle(-inv_sqrt2, -inv_sqrt2);
    const br = fresnelAngle(inv_sqrt2, inv_sqrt2);
    const tr = fresnelAngle(inv_sqrt2, -inv_sqrt2);
    const bl = fresnelAngle(-inv_sqrt2, inv_sqrt2);
    try std.testing.expectApproxEqAbs(tl, br, 1e-4);
    try std.testing.expectApproxEqAbs(tr, bl, 1e-4);
    try std.testing.expect(tl > tr and tr > 0.1 and tl < 0.5);

    // Dark outer contour concentrates on side caps and fades cleanly to 0 at top/bottom.
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), outerRimAngleDark(0, -1), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), outerRimAngleDark(-1, 0), 1e-4);

    // Light outer hairline is crispest on side caps and softest on top/bottom.
    try std.testing.expect(outerRimAngleLight(-1, 0) > outerRimAngleLight(0, -1));
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), outerRimAngleLight(-1, 0), 1e-4);
    try std.testing.expect(outerRimAngleLight(0, -1) > 0.25 and outerRimAngleLight(0, -1) < 0.45);
}
