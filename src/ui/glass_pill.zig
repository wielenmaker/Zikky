//! A liquid-glass pill surface with layered optical refraction, Fresnel
//! specular rim highlights, and a soft dual-layer drop shadow underneath.

const std = @import("std");
const gooey = @import("gooey");
const theme = @import("../theme.zig");

const ui = gooey.ui;
const Cx = gooey.Cx;
const Color = gooey.Color;
const PathMesh = gooey.scene.PathMesh;
const PathInstance = gooey.scene.PathInstance;

const arc_steps: usize = 24;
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

            const ambient: ui.ShadowConfig = if (dark)
                .{ .blur_radius = 12, .offset_y = 3.5, .color = Color.rgba(0, 0, 0, 0.42) }
            else
                .{ .blur_radius = 10, .offset_y = 3.0, .color = Color.rgba(0, 0, 0, 0.06) };

            const contact: ui.ShadowConfig = if (dark)
                .{ .blur_radius = 2.5, .offset_y = 1.0, .color = Color.rgba(0, 0, 0, 0.24) }
            else
                .{ .blur_radius = 2.0, .offset_y = 1.0, .color = Color.rgba(0, 0, 0, 0.035) };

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

noinline fn paint(ctx: *ui.DrawContext, comptime hovered: bool) void {
    const w = ctx.width();
    const h = ctx.height();
    if (w < 4 or h < 4) return;

    const dark = theme.color.dark;
    const boost: f32 = if (hovered) 0.03 else 0.0;

    // 1. Calm, airy frosted glass body (subtle Apple Liquid Glass uniformity).
    var body = ui.LinearGradient.init(0, 0, 0, h);
    if (dark) {
        _ = body
            .addStopColor(0.00, Color.rgba(0.28, 0.28, 0.28, 0.58 + boost))
            .addStopColor(0.45, Color.rgba(0.21, 0.21, 0.21, 0.68 + boost))
            .addStopColor(0.85, Color.rgba(0.19, 0.19, 0.19, 0.70 + boost))
            .addStopColor(1.00, Color.rgba(0.25, 0.25, 0.25, 0.62 + boost));
    } else {
        _ = body
            .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.96 + boost))
            .addStopColor(0.45, Color.rgba(0.992, 0.992, 0.992, 0.91 + boost))
            .addStopColor(0.85, Color.rgba(0.985, 0.985, 0.985, 0.90 + boost))
            .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.95 + boost));
    }
    fillPillGradient(ctx, 0, 0, w, h, &body);

    // 2. Whisper-subtle optical light falloff inside the concentric capsule.
    if (w > 4 and h > 4) {
        var optics = ui.LinearGradient.init(0, 1.0, 0, h - 1.0);
        if (dark) {
            _ = optics
                .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.07))
                .addStopColor(0.30, Color.rgba(1.0, 1.0, 1.0, 0.015))
                .addStopColor(0.55, Color.rgba(1.0, 1.0, 1.0, 0.0))
                .addStopColor(0.80, Color.rgba(1.0, 1.0, 1.0, 0.0))
                .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.04));
        } else {
            _ = optics
                .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.22))
                .addStopColor(0.30, Color.rgba(1.0, 1.0, 1.0, 0.04))
                .addStopColor(0.55, Color.rgba(1.0, 1.0, 1.0, 0.0))
                .addStopColor(0.80, Color.rgba(1.0, 1.0, 1.0, 0.0))
                .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.14));
        }
        fillPillGradient(ctx, 1.0, 1.0, w - 2.0, h - 2.0, &optics);
    }

    // 3. Delicate inner optical bevel + fine Fresnel hairline.
    if (dark) {
        var glow = ui.LinearGradient.init(w * 0.15, 0, w * 0.85, h);
        _ = glow
            .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.05))
            .addStopColor(0.45, Color.rgba(1.0, 1.0, 1.0, 0.008))
            .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.035));
        strokePillGradient(ctx, 0.5, 0.5, w - 1.0, h - 1.0, 2.2, &glow);

        var fresnel = ui.LinearGradient.init(w * 0.15, 0, w * 0.85, h);
        _ = fresnel
            .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.26))
            .addStopColor(0.38, Color.rgba(1.0, 1.0, 1.0, 0.08))
            .addStopColor(0.70, Color.rgba(1.0, 1.0, 1.0, 0.07))
            .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.18));
        strokePillGradient(ctx, 0, 0, w, h, 0.85, &fresnel);
    } else {
        // Barely-there inner edge softness (matches Apple's subtle liquid-glass lip).
        var depth = ui.LinearGradient.init(0, 0, 0, h);
        _ = depth
            .addStopColor(0.00, Color.rgba(0.0, 0.0, 0.0, 0.012))
            .addStopColor(0.50, Color.rgba(0.0, 0.0, 0.0, 0.022))
            .addStopColor(1.00, Color.rgba(0.0, 0.0, 0.0, 0.026));
        strokePillGradient(ctx, 0.8, 0.8, w - 1.6, h - 1.6, 2.2, &depth);

        // Crisp subtle white inner catchlight.
        var fresnel = ui.LinearGradient.init(w * 0.15, 0, w * 0.85, h);
        _ = fresnel
            .addStopColor(0.00, Color.rgba(1.0, 1.0, 1.0, 0.88))
            .addStopColor(0.40, Color.rgba(1.0, 1.0, 1.0, 0.25))
            .addStopColor(0.70, Color.rgba(1.0, 1.0, 1.0, 0.20))
            .addStopColor(1.00, Color.rgba(1.0, 1.0, 1.0, 0.62));
        strokePillGradient(ctx, 0.5, 0.5, w - 1.0, h - 1.0, 1.0, &fresnel);

        // Ultra-fine delicate outer glass rim (light top, soft silver sides/bottom).
        var rim = ui.LinearGradient.init(0, 0, 0, h);
        _ = rim
            .addStopColor(0.00, Color.rgba(0.0, 0.0, 0.0, 0.035))
            .addStopColor(0.50, Color.rgba(0.0, 0.0, 0.0, 0.075))
            .addStopColor(1.00, Color.rgba(0.0, 0.0, 0.0, 0.085));
        strokePillGradient(ctx, 0, 0, w, h, 0.75, &rim);
    }
}

fn pillPoint(i: usize, cx_l: f32, cx_r: f32, cy: f32, rad: f32) [2]f32 {
    const half_pi = std.math.pi * 0.5;
    if (i <= arc_steps) {
        const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(arc_steps));
        const a = -half_pi + std.math.pi * t;
        return .{ cx_r + @cos(a) * rad, cy + @sin(a) * rad };
    } else {
        const j = i - (arc_steps + 1);
        const t = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(arc_steps));
        const a = half_pi + std.math.pi * t;
        return .{ cx_l + @cos(a) * rad, cy + @sin(a) * rad };
    }
}

noinline fn fillPillGradient(
    ctx: *ui.DrawContext,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    grad: *const ui.LinearGradient,
) void {
    if (w <= 0 or h <= 0) return;
    const r = @min(w, h) * 0.5;
    const cx_l = x + r;
    const cx_r = x + w - r;
    const cy = y + h * 0.5;

    var mesh = PathMesh.init();
    mesh.bounds = gooey.scene.Bounds.init(x, y, w, h);

    // Center vertex of convex triangle fan.
    mesh.vertices.appendAssumeCapacity(.{ .x = x + w * 0.5, .y = cy, .u = 0.5, .v = 0.5 });
    for (0..ring_points) |i| {
        const pt = pillPoint(i, cx_l, cx_r, cy, r);
        mesh.vertices.appendAssumeCapacity(.{
            .x = pt[0],
            .y = pt[1],
            .u = (pt[0] - x) / w,
            .v = (pt[1] - y) / h,
        });
    }
    for (0..ring_points) |i| {
        const curr: u32 = @intCast(1 + i);
        const next: u32 = @intCast(1 + ((i + 1) % ring_points));
        mesh.indices.appendAssumeCapacity(0);
        mesh.indices.appendAssumeCapacity(curr);
        mesh.indices.appendAssumeCapacity(next);
    }

    emitMeshGradient(ctx, &mesh, grad);
}

noinline fn strokePillGradient(
    ctx: *ui.DrawContext,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    thickness: f32,
    grad: *const ui.LinearGradient,
) void {
    if (w <= 0 or h <= 0 or thickness <= 0) return;
    const r_out = @min(w, h) * 0.5;
    const r_in = @max(0, r_out - thickness);
    const cx_l = x + r_out;
    const cx_r = x + w - r_out;
    const cy = y + h * 0.5;

    var mesh = PathMesh.init();
    mesh.bounds = gooey.scene.Bounds.init(x, y, w, h);

    // Outer contour: 0 .. ring_points-1
    for (0..ring_points) |i| {
        const pt = pillPoint(i, cx_l, cx_r, cy, r_out);
        mesh.vertices.appendAssumeCapacity(.{
            .x = pt[0],
            .y = pt[1],
            .u = (pt[0] - x) / w,
            .v = (pt[1] - y) / h,
        });
    }
    // Concentric inner contour: ring_points .. 2*ring_points-1
    for (0..ring_points) |i| {
        const pt = pillPoint(i, cx_l, cx_r, cy, r_in);
        mesh.vertices.appendAssumeCapacity(.{
            .x = pt[0],
            .y = pt[1],
            .u = (pt[0] - x) / w,
            .v = (pt[1] - y) / h,
        });
    }

    const base: u32 = @intCast(ring_points);
    for (0..ring_points) |i| {
        const out0: u32 = @intCast(i);
        const out1: u32 = @intCast((i + 1) % ring_points);
        const in0: u32 = base + out0;
        const in1: u32 = base + out1;
        mesh.indices.appendAssumeCapacity(out0);
        mesh.indices.appendAssumeCapacity(out1);
        mesh.indices.appendAssumeCapacity(in1);
        mesh.indices.appendAssumeCapacity(out0);
        mesh.indices.appendAssumeCapacity(in1);
        mesh.indices.appendAssumeCapacity(in0);
    }

    emitMeshGradient(ctx, &mesh, grad);
}

fn emitMeshGradient(
    ctx: *ui.DrawContext,
    mesh: *const PathMesh,
    grad: *const ui.LinearGradient,
) void {
    const mesh_ref = ctx.scene.mesh_pool.allocateFrame(mesh.*) catch return;
    const b = mesh.bounds;
    const bw = if (b.size.width > 0) b.size.width else 1;
    const bh = if (b.size.height > 0) b.size.height else 1;

    const start_u = (grad.start_x - b.origin.x) / bw;
    const start_v = (grad.start_y - b.origin.y) / bh;
    const end_u = (grad.end_x - b.origin.x) / bw;
    const end_v = (grad.end_y - b.origin.y) / bh;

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
