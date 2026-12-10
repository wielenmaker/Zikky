//! Trackpad two-finger horizontal swipe to reveal or hide the sidebar.
//!
//! macOS delivers two-finger trackpad swipes as precise `scroll` events with
//! `phase` (`may_begin` -> `began` -> `changed` -> `ended`/`cancelled`) and
//! post-lift `momentum_phase`. Swiping right (`delta.x > 0`, content moving
//! right past the left edge) reveals the sidebar when it is closed; swiping
//! left (`delta.x < 0`) hides it—both over the sidebar and over the editor
//! whenever the editor has no horizontal scroll overflow to consume.
//!
//! When no folder is open (`s.noFolder()`), swipes are silently ignored so
//! accidental trackpad gestures never pop up the modal folder alert (`⌘\` or
//! the sidebar button still prompt to open a folder).

const std = @import("std");
const gooey = @import("gooey");
const theme = @import("../theme.zig");
const AppState = @import("../state.zig").AppState;
const rename = @import("rename.zig");
const terminal = @import("../terminal/terminal.zig");

const ScrollEvent = gooey.input.ScrollEvent;

/// Net horizontal trackpad travel (in points) required to toggle the sidebar.
pub const trigger_threshold: f64 = 36.0;
/// Travel (in points) before locking a gesture as horizontal vs rejected.
pub const axis_lock_distance: f64 = 10.0;
/// Horizontal travel must be at least this multiple of vertical travel.
pub const horizontal_ratio: f64 = 1.5;
/// Minimum interval after a trigger before another swipe can toggle again.
pub const cooldown_us: i64 = 350_000;
/// Gap that starts a new gesture when events carry no AppKit phase.
pub const gesture_gap_us: i64 = 150_000;

pub const Action = enum {
    none,
    open_sidebar,
    close_sidebar,
};

pub const Context = struct {
    sidebar_open: bool,
    has_folder: bool,
    /// Pointer is over the open sidebar (`0 <= x < theme.sidebar_width`).
    over_sidebar: bool,
    /// The editor under the pointer is scrolled horizontally away from column 0.
    editor_scrolled_x: bool,
    /// The editor under the pointer can scroll horizontally (unwrapped long lines).
    editor_can_scroll_x: bool = false,
};

pub const Result = struct {
    action: Action = .none,
    consume: bool = false,
};

pub const Detector = struct {
    state: State = .idle,
    target: Target = .none,
    sum_x: f64 = 0,
    abs_x: f64 = 0,
    abs_y: f64 = 0,
    last_event_us: i64 = 0,
    last_trigger_us: i64 = 0,
    /// Consume inertia events immediately following a gesture that triggered.
    consume_momentum: bool = false,

    const State = enum {
        idle,
        tracking,
        horizontal,
        rejected,
        triggered,
    };

    const Target = enum {
        none,
        open,
        close,
    };

    /// Clears the active gesture accumulator while keeping cooldown history.
    pub fn resetGesture(self: *Detector) void {
        self.state = .idle;
        self.target = .none;
        self.sum_x = 0;
        self.abs_x = 0;
        self.abs_y = 0;
    }

    /// Processes a scroll event and returns whether to toggle the sidebar and
    /// whether to consume the event.
    pub fn handle(self: *Detector, e: ScrollEvent, ctx: Context) Result {
        // Post-lift inertia never triggers a swipe. Consume it only when it
        // trails a gesture that just toggled the sidebar, so normal momentum
        // scrolling in the editor and file tree stays untouched.
        if (e.momentum_phase != .none) {
            const consume = self.consume_momentum;
            if (e.momentum_phase == .ended or e.momentum_phase == .cancelled) {
                self.consume_momentum = false;
            }
            return .{ .consume = consume };
        }

        // Any non-momentum scroll event ends any previous momentum stream.
        self.consume_momentum = false;

        // Only unmodified precise trackpad gestures count as swipes.
        if (!e.precise or hasModifiers(e.modifiers)) {
            if (self.state != .idle) self.resetGesture();
            return .{};
        }

        switch (e.phase) {
            .may_begin => {
                self.resetGesture();
                return .{};
            },
            .began => {
                self.beginGesture(ctx, e.time_us);
                return self.accumulate(e.delta.x, e.delta.y, ctx, e.time_us);
            },
            .stationary => {
                self.last_event_us = e.time_us;
                return .{ .consume = self.state == .triggered or self.state == .horizontal };
            },
            .changed => {
                if (self.state == .idle) self.beginGesture(ctx, e.time_us);
                return self.accumulate(e.delta.x, e.delta.y, ctx, e.time_us);
            },
            .ended, .cancelled => {
                const was_triggered = self.state == .triggered;
                self.resetGesture();
                if (was_triggered and e.phase == .ended) self.consume_momentum = true;
                return .{ .consume = was_triggered };
            },
            .none => {
                // Fallback for precise devices / synthetic events without phases.
                if (self.state == .idle or self.isGapElapsed(e.time_us)) {
                    self.beginGesture(ctx, e.time_us);
                }
                return self.accumulate(e.delta.x, e.delta.y, ctx, e.time_us);
            },
        }
    }

    fn beginGesture(self: *Detector, ctx: Context, now_us: i64) void {
        self.resetGesture();
        self.last_event_us = now_us;

        if (self.inCooldown(now_us)) {
            self.state = .rejected;
            return;
        }

        if (!ctx.sidebar_open) {
            if (!ctx.has_folder or ctx.editor_scrolled_x) {
                self.state = .rejected;
                return;
            }
            self.state = .tracking;
            self.target = .open;
        } else {
            if (!ctx.over_sidebar and ctx.editor_can_scroll_x) {
                self.state = .rejected;
                return;
            }
            self.state = .tracking;
            self.target = .close;
        }
    }

    fn accumulate(self: *Detector, dx: f64, dy: f64, ctx: Context, now_us: i64) Result {
        self.last_event_us = now_us;

        switch (self.state) {
            .idle, .rejected => return .{},
            .triggered => return .{ .consume = true },
            .tracking, .horizontal => {},
        }

        // Reject if eligibility changes mid-gesture (e.g. editor scrolled right).
        if (self.target == .open and (!ctx.has_folder or ctx.sidebar_open or ctx.editor_scrolled_x)) {
            self.state = .rejected;
            return .{};
        }
        if (self.target == .close and (!ctx.sidebar_open or (!ctx.over_sidebar and ctx.editor_can_scroll_x))) {
            self.state = .rejected;
            return .{};
        }

        self.sum_x += dx;
        self.abs_x += @abs(dx);
        self.abs_y += @abs(dy);

        if (self.state == .tracking) {
            if (self.abs_x + self.abs_y < axis_lock_distance) return .{};
            if (self.abs_x < self.abs_y * horizontal_ratio) {
                self.state = .rejected;
                return .{};
            }
            const wrong_dir = switch (self.target) {
                .open => self.sum_x <= 0,
                .close => self.sum_x >= 0,
                .none => true,
            };
            if (wrong_dir) {
                self.state = .rejected;
                return .{};
            }
            self.state = .horizontal;
        }

        const directional_x = switch (self.target) {
            .open => self.sum_x,
            .close => -self.sum_x,
            .none => return .{},
        };

        // Reversed past the starting point: reject back-and-forth wiggles.
        if (directional_x < 0) {
            self.state = .rejected;
            return .{};
        }

        if (directional_x >= trigger_threshold and directional_x >= self.abs_y * horizontal_ratio) {
            self.state = .triggered;
            self.last_trigger_us = now_us;
            return .{
                .action = switch (self.target) {
                    .open => .open_sidebar,
                    .close => .close_sidebar,
                    .none => .none,
                },
                .consume = true,
            };
        }

        return .{ .consume = self.state == .horizontal };
    }

    fn inCooldown(self: *const Detector, now_us: i64) bool {
        if (self.last_trigger_us <= 0 or now_us <= 0) return false;
        if (now_us < self.last_trigger_us) return false;
        return (now_us - self.last_trigger_us) < cooldown_us;
    }

    fn isGapElapsed(self: *const Detector, now_us: i64) bool {
        if (now_us <= 0 or self.last_event_us <= 0) return false;
        return now_us < self.last_event_us or (now_us - self.last_event_us) >= gesture_gap_us;
    }
};

var detector: Detector = .{};

/// Its part of `Window.key_capture`: watches trackpad scroll gestures to open
/// or close the sidebar without interfering with normal scrolling.
pub fn capture(s: *AppState, g: *gooey.Window, event: gooey.input.InputEvent) bool {
    const e = switch (event) {
        .scroll => |ev| ev,
        .mouse_down => {
            detector.resetGesture();
            return false;
        },
        else => return false,
    };

    if (rename.node != null or s.term.drag or s.term.selecting or g.getActiveDrag() != null) {
        detector.resetGesture();
        return false;
    }

    const over_sidebar = s.sidebar_open and e.position.x >= 0 and e.position.x < theme.sidebar_width;
    const over_terminal = terminal.shown(s) != null and rectContains(s.term.rect, e.position);
    const over_editor = isOverEditor(e.position, g.height, over_sidebar, over_terminal);

    const result = detector.handle(e, .{
        .sidebar_open = s.sidebar_open,
        .has_folder = !s.noFolder(),
        .over_sidebar = over_sidebar,
        .editor_scrolled_x = over_editor and isEditorScrolledX(s, g),
        .editor_can_scroll_x = over_editor and editorCanScrollX(s, g),
    });

    switch (result.action) {
        .none => {},
        .open_sidebar => {
            if (!s.noFolder() and !s.sidebar_open) {
                s.sidebar_open = true;
                g.requestRender();
            }
        },
        .close_sidebar => {
            if (s.sidebar_open) {
                s.sidebar_open = false;
                g.requestRender();
            }
        },
    }
    return result.consume;
}

fn hasModifiers(m: gooey.input.Modifiers) bool {
    return m.shift or m.ctrl or m.alt or m.cmd;
}

fn isEditorScrolledX(s: *AppState, g: *gooey.Window) bool {
    const ce = s.editor(g) orelse return false;
    return ce.text_area.scroll_offset_x > 0.5 or ce.text_area.scroll_target_x > 0.5;
}

fn editorCanScrollX(s: *AppState, g: *gooey.Window) bool {
    const ce = s.editor(g) orelse return false;
    const ta = &ce.text_area;
    if (ta.soft_wrap) return false;
    return ta.content_width + 2 > ta.bounds.width + 0.5;
}

/// Whether `pos` lies inside the editor region (below the titlebar/tab bar,
/// above the status footer, and outside the sidebar and terminal).
pub fn isOverEditor(
    pos: gooey.core.Point(f64),
    window_height: f32,
    over_sidebar: bool,
    over_terminal: bool,
) bool {
    if (over_sidebar or over_terminal) return false;
    const footer_top: f64 = @max(0.0, @as(f64, window_height) - @as(f64, theme.footer_height));
    return pos.x >= theme.inset and pos.y >= theme.titlebar_height and pos.y < footer_top;
}

fn rectContains(r: terminal.Rect, p: gooey.core.Point(f64)) bool {
    const x: f32 = @floatCast(p.x);
    const y: f32 = @floatCast(p.y);
    return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h;
}

// =============================================================================
// Tests
// =============================================================================

fn scrollEv(
    dx: f64,
    dy: f64,
    phase: gooey.input.ScrollPhase,
    momentum: gooey.input.ScrollPhase,
    time_us: i64,
) ScrollEvent {
    return .{
        .position = .{ .x = 200, .y = 200 },
        .delta = .{ .x = dx, .y = dy },
        .modifiers = .{},
        .time_us = time_us,
        .precise = true,
        .phase = phase,
        .momentum_phase = momentum,
    };
}

test "swipe right opens closed sidebar past threshold and triggers once per gesture" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .may_begin, .none, 1000), closed));
    // Below axis_lock_distance (10pt): tracking, not consumed yet.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(8, 1, .began, .none, 2000), closed));
    // Past axis_lock_distance (10pt) with horizontal dominance: locked and consumed to avoid vertical jitter.
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(12, 2, .changed, .none, 10_000), closed));
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(12, 2, .changed, .none, 18_000), closed));

    // Crossing 36pt triggers open_sidebar and consumes the event.
    const triggered = d.handle(scrollEv(10, 0, .changed, .none, 26_000), closed);
    try std.testing.expectEqual(Action.open_sidebar, triggered.action);
    try std.testing.expect(triggered.consume);

    // Remaining events of the same gesture are consumed without re-triggering.
    const open_ctx: Context = .{ .sidebar_open = true, .has_folder = true, .over_sidebar = true, .editor_scrolled_x = false };
    const tail = d.handle(scrollEv(30, 0, .changed, .none, 34_000), open_ctx);
    try std.testing.expectEqual(Action.none, tail.action);
    try std.testing.expect(tail.consume);

    // Gesture end + trailing momentum are consumed without triggering.
    const ended = d.handle(scrollEv(0, 0, .ended, .none, 42_000), open_ctx);
    try std.testing.expectEqual(Action.none, ended.action);
    try std.testing.expect(ended.consume);

    const mom1 = d.handle(scrollEv(15, 0, .none, .began, 50_000), open_ctx);
    try std.testing.expectEqual(Action.none, mom1.action);
    try std.testing.expect(mom1.consume);

    const mom_end = d.handle(scrollEv(0, 0, .none, .ended, 90_000), open_ctx);
    try std.testing.expectEqual(Action.none, mom_end.action);
    try std.testing.expect(mom_end.consume);

    // Normal momentum afterward is not consumed.
    const later_mom = d.handle(scrollEv(0, -10, .none, .changed, 120_000), open_ctx);
    try std.testing.expectEqual(Result{}, later_mom);
}

test "sub-threshold horizontal swipe does not trigger" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(15, 0, .began, .none, 1000), closed));
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(15, 0, .changed, .none, 9000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 17_000), closed));
}

test "vertical and diagonal scrolling are rejected and never consumed" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    // Predominantly vertical scroll with horizontal drift totaling > 64pt.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(10, -25, .began, .none, 1000), closed));
    for (0..8) |i| {
        const t: i64 = 10_000 + @as(i64, @intCast(i)) * 8000;
        try std.testing.expectEqual(Result{}, d.handle(scrollEv(12, -25, .changed, .none, t), closed));
    }
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 90_000), closed));

    // Vertical start followed by pure horizontal motion in the same gesture stays rejected.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(2, 20, .began, .none, 200_000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(80, 0, .changed, .none, 208_000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 216_000), closed));

    // Nearly diagonal (45 deg, ratio 1.0 < 2.0) is rejected.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(40, 35, .began, .none, 300_000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(40, 35, .changed, .none, 308_000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 316_000), closed));
}

test "horizontally scrolled editor blocks reveal even when coasting back to column 0" {
    var d: Detector = .{};
    const scrolled: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = true };
    const at_zero: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    // Gesture begins while editor is horizontally scrolled; reaches column 0 and overshoots.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(30, 0, .began, .none, 1000), scrolled));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(40, 0, .changed, .none, 9000), at_zero));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(50, 0, .changed, .none, 17_000), at_zero));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 25_000), at_zero));

    // Momentum after lifting never triggers either (and is not consumed).
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(80, 0, .none, .began, 33_000), at_zero));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(80, 0, .none, .changed, 41_000), at_zero));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .none, .ended, 49_000), at_zero));

    // A fresh swipe started at column 0 now succeeds.
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(20, 0, .began, .none, 100_000), at_zero));
    const res = d.handle(scrollEv(20, 0, .changed, .none, 108_000), at_zero);
    try std.testing.expectEqual(Action.open_sidebar, res.action);
    try std.testing.expect(res.consume);
}

test "swiping left then reversing right in one gesture stays rejected" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-25, 0, .began, .none, 1000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(120, 0, .changed, .none, 9000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 17_000), closed));
}

test "cooldown prevents rapid back-to-back toggles" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };
    const over_bar: Context = .{ .sidebar_open = true, .has_folder = true, .over_sidebar = true, .editor_scrolled_x = false };

    // First swipe opens at t = 1_000_000.
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(20, 0, .began, .none, 990_000), closed));
    const open_res = d.handle(scrollEv(20, 0, .changed, .none, 1_000_000), closed);
    try std.testing.expectEqual(Action.open_sidebar, open_res.action);
    _ = d.handle(scrollEv(0, 0, .ended, .none, 1_010_000), over_bar);

    // Immediate swipe left at t = 1_100_000 (100ms < 350ms cooldown) is blocked.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-25, 0, .began, .none, 1_100_000), over_bar));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-25, 0, .changed, .none, 1_108_000), over_bar));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 1_116_000), over_bar));

    // After cooldown elapses (t = 1_400_000 >= 1_350_000), swipe left over sidebar closes it.
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(-20, 0, .began, .none, 1_400_000), over_bar));
    const close_res = d.handle(scrollEv(-20, 0, .changed, .none, 1_408_000), over_bar);
    try std.testing.expectEqual(Action.close_sidebar, close_res.action);
    try std.testing.expect(close_res.consume);
}

test "noFolder silently ignores swipe right" {
    var d: Detector = .{};
    const no_folder: Context = .{ .sidebar_open = false, .has_folder = false, .over_sidebar = false, .editor_scrolled_x = false };

    try std.testing.expectEqual(Result{}, d.handle(scrollEv(40, 0, .began, .none, 1000), no_folder));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(50, 0, .changed, .none, 9000), no_folder));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 17_000), no_folder));
}

test "swipe left closes over editor when no horizontal overflow, and over sidebar always" {
    var d: Detector = .{};
    const editor_overflow: Context = .{ .sidebar_open = true, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false, .editor_can_scroll_x = true };
    const editor_wrapped: Context = .{ .sidebar_open = true, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false, .editor_can_scroll_x = false };
    const open_over_sidebar: Context = .{ .sidebar_open = true, .has_folder = true, .over_sidebar = true, .editor_scrolled_x = false, .editor_can_scroll_x = true };

    // Over unwrapped overflowing editor: swipe left scrolls horizontally, never closes sidebar.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-25, 0, .began, .none, 1000), editor_overflow));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-25, 0, .changed, .none, 9000), editor_overflow));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 17_000), editor_overflow));

    // Over editor with no horizontal overflow (e.g. soft_wrap on): swipe left closes sidebar.
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(-20, 0, .began, .none, 50_000), editor_wrapped));
    const close_editor = d.handle(scrollEv(-20, 0, .changed, .none, 58_000), editor_wrapped);
    try std.testing.expectEqual(Action.close_sidebar, close_editor.action);
    try std.testing.expect(close_editor.consume);
    _ = d.handle(scrollEv(0, 0, .ended, .none, 66_000), editor_wrapped);

    // Over sidebar: swipe left closes sidebar even when editor overflows horizontally.
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(-20, 0, .began, .none, 500_000), open_over_sidebar));
    const res = d.handle(scrollEv(-20, 0, .changed, .none, 508_000), open_over_sidebar);
    try std.testing.expectEqual(Action.close_sidebar, res.action);
    try std.testing.expect(res.consume);
}

test "non-precise wheel and modified scrolls are ignored" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    var wheel = scrollEv(100, 0, .none, .none, 1000);
    wheel.precise = false;
    try std.testing.expectEqual(Result{}, d.handle(wheel, closed));

    var shifted = scrollEv(100, 0, .began, .none, 2000);
    shifted.modifiers.shift = true;
    try std.testing.expectEqual(Result{}, d.handle(shifted, closed));

    var cmd_ev = scrollEv(100, 0, .began, .none, 3000);
    cmd_ev.modifiers.cmd = true;
    try std.testing.expectEqual(Result{}, d.handle(cmd_ev, closed));
}

test "phase-less precise scroll fallback uses gap segmentation and cooldown" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };
    const over_bar: Context = .{ .sidebar_open = true, .has_folder = true, .over_sidebar = true, .editor_scrolled_x = false };

    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(20, 0, .none, .none, 1_000_000), closed));
    const open_res = d.handle(scrollEv(20, 0, .none, .none, 1_016_000), closed);
    try std.testing.expectEqual(Action.open_sidebar, open_res.action);
    try std.testing.expect(open_res.consume);

    // Continued stream within gesture_gap_us stays latched and consumed.
    const tail = d.handle(scrollEv(30, 0, .none, .none, 1_032_000), over_bar);
    try std.testing.expectEqual(Action.none, tail.action);
    try std.testing.expect(tail.consume);

    // After gesture_gap_us (200ms) but still inside cooldown_us (350ms): rejected.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-80, 0, .none, .none, 1_232_000), over_bar));

    // After both gap and cooldown elapse: new gesture closes sidebar.
    const close_res = d.handle(scrollEv(-80, 0, .none, .none, 1_500_000), over_bar);
    try std.testing.expectEqual(Action.close_sidebar, close_res.action);
    try std.testing.expect(close_res.consume);
}

test "reversing past origin after horizontal lock rejects back-and-forth wiggles" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    // Lock horizontal rightward (+20pt), then reverse past origin (-25pt), then swipe right (+100pt).
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(20, 0, .began, .none, 1000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(-25, 0, .changed, .none, 9000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(100, 0, .changed, .none, 17_000), closed));
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .ended, .none, 25_000), closed));
}

test "zero-delta began, stationary pause, cancelled gesture, and resetGesture preserve cooldown" {
    var d: Detector = .{};
    const closed: Context = .{ .sidebar_open = false, .has_folder = true, .over_sidebar = false, .editor_scrolled_x = false };

    // Zero-delta began followed by stationary pause still completes the swipe.
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(0, 0, .began, .none, 1_000_000), closed));
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(20, 0, .changed, .none, 1_008_000), closed));
    try std.testing.expectEqual(Result{ .consume = true }, d.handle(scrollEv(0, 0, .stationary, .none, 1_016_000), closed));
    const open_res = d.handle(scrollEv(20, 0, .changed, .none, 1_024_000), closed);
    try std.testing.expectEqual(Action.open_sidebar, open_res.action);
    try std.testing.expect(open_res.consume);

    // Cancelled after trigger consumes the cancel event without suppressing later momentum.
    const cancel_res = d.handle(scrollEv(0, 0, .cancelled, .none, 1_032_000), closed);
    try std.testing.expectEqual(Action.none, cancel_res.action);
    try std.testing.expect(cancel_res.consume);
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(10, 0, .none, .began, 1_040_000), closed));

    // resetGesture clears partial progress while keeping cooldown active.
    d.resetGesture();
    try std.testing.expectEqual(Result{}, d.handle(scrollEv(80, 0, .began, .none, 1_100_000), closed));
}

test "isOverEditor excludes footer, titlebar, sidebar, and terminal regions" {
    const win_h: f32 = 820;
    const footer_y: f64 = @as(f64, win_h) - @as(f64, theme.footer_height);

    // Inside editor bounds.
    try std.testing.expect(isOverEditor(.{ .x = 200, .y = 200 }, win_h, false, false));
    try std.testing.expect(isOverEditor(.{ .x = theme.inset, .y = theme.titlebar_height }, win_h, false, false));
    try std.testing.expect(isOverEditor(.{ .x = 200, .y = footer_y - 0.5 }, win_h, false, false));

    // Over the status footer: not over editor (so swipe-right still reveals sidebar even if editor scrolled).
    try std.testing.expect(!isOverEditor(.{ .x = 200, .y = footer_y }, win_h, false, false));
    try std.testing.expect(!isOverEditor(.{ .x = 200, .y = win_h - 4 }, win_h, false, false));

    // Over titlebar, left inset, sidebar, or terminal: not over editor.
    try std.testing.expect(!isOverEditor(.{ .x = 200, .y = theme.titlebar_height - 1 }, win_h, false, false));
    try std.testing.expect(!isOverEditor(.{ .x = theme.inset - 1, .y = 200 }, win_h, false, false));
    try std.testing.expect(!isOverEditor(.{ .x = 200, .y = 200 }, win_h, true, false));
    try std.testing.expect(!isOverEditor(.{ .x = 200, .y = 200 }, win_h, false, true));
}
