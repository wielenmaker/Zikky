//! Live LSP backend coordinator: attaches `StdioTransport` to `AppState.lsp`,
//! auto-starts installed language servers for the active file's language and
//! workspace, drains incoming JSON-RPC messages on render ticks, and keeps
//! open/edited/saved/closed tabs synchronized with the server.

const std = @import("std");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const tabs = @import("../editor/tabs.zig");
const store = @import("../store.zig");
const Settings = @import("../settings/settings.zig").Settings;
const settings_window = @import("../settings/settings_window.zig");
const lsp = @import("lsp.zig");
const protocol = @import("protocol.zig");
const features = @import("features.zig");
const StdioTransport = @import("stdio_transport.zig").StdioTransport;

const alloc = std.heap.smp_allocator;

const OpenDoc = struct {
    path_buf: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    version: i32 = 1,
    revision: u64 = 0,

    fn path(self: *const OpenDoc) []const u8 {
        return self.path_buf[0..self.path_len];
    }

    fn setPath(self: *OpenDoc, p: []const u8) void {
        self.path_len = @min(p.len, self.path_buf.len);
        @memcpy(self.path_buf[0..self.path_len], p[0..self.path_len]);
    }
};

var transport: ?StdioTransport = null;
var window: ?*gooey.Window = null;
var running_server: []const u8 = "";
var running_root_buf: [std.fs.max_path_bytes]u8 = undefined;
var running_root_len: usize = 0;
var unavailable_server: []const u8 = "";
var manual_stop: bool = false;
var docs: [tabs.max]OpenDoc = undefined;
var doc_count: usize = 0;

pub const RequestKind = enum(u8) {
    completion,
    hover,
    definition,
    references,
    formatting,
    rename,
    code_action,
};

const kind_count = std.enums.values(RequestKind).len;

const FeatureSlot = struct {
    pending_id: ?u64 = null,
    ready_id: u64 = 0,
    ready_json: ?[]u8 = null,
};

var slots: [kind_count]FeatureSlot = @splat(.{});

pub const ResponsePayload = struct {
    request_id: u64,
    json: []u8,

    pub fn deinit(self: *ResponsePayload) void {
        alloc.free(self.json);
        self.json = &.{};
    }
};

pub const CompletionPayload = ResponsePayload;

fn runningRoot() []const u8 {
    return running_root_buf[0..running_root_len];
}

fn setRunningRoot(root: []const u8) void {
    running_root_len = @min(root.len, running_root_buf.len);
    @memcpy(running_root_buf[0..running_root_len], root[0..running_root_len]);
}

fn onLspEvent() void {
    if (window) |g| if (g.platform_window) |pw| pw.requestRender();
}

pub fn init(g: *gooey.Window) void {
    window = g;
    if (transport == null) {
        transport = StdioTransport.init(alloc, g.io, onLspEvent);
    }
}

/// Called each frame after `editor_panel.syncActiveTab`: drains incoming LSP
/// messages, starts/switches language servers when an installed server matches
/// the active file, and syncs open/changed/closed documents.
pub fn sync(s: *AppState, g: *gooey.Window) void {
    init(g);
    const tr = &(transport.?);
    if (s.lsp.transport == null) s.lsp.attachTransport(tr.transport());

    // 1. Drain any incoming JSON-RPC payloads queued by the reader thread.
    const msgs = tr.drainMessages(alloc);
    defer tr.freeMessages(alloc, msgs);
    for (msgs) |m| {
        if (!routeFeatureResponse(m)) {
            s.lsp.handleMessage(alloc, m);
        }
    }

    // 2. Detect unexpected child exit so status never hangs in `.starting`/`.ready`.
    if (tr.exited.load(.acquire) and (s.lsp.status == .starting or s.lsp.status == .ready)) {
        s.lsp.markError("Exited");
        doc_count = 0;
        manual_stop = true;
    }

    // 3. Auto-start (or switch) the server for the active real file when enabled and installed.
    const active_path = s.lsp.activePath();
    if (!s.settings.lsp_enabled) {
        if (running_server.len > 0 or s.lsp.status != .off) {
            stopCurrent(s);
            s.autocomplete.open = false;
            s.problems.open = false;
        }
    } else if (active_path.len > 0) {
        if (lsp.serverForLanguage(s.lsp.language_id)) |spec| {
            if (!s.settings.lspServerEnabled(spec.name)) {
                if (running_server.len > 0) {
                    stopCurrent(s);
                    s.autocomplete.open = false;
                    s.problems.open = false;
                }
            } else {
                const root = workspaceRoot(s, active_path);
                const server_changed = !std.mem.eql(u8, running_server, spec.name) or !std.mem.eql(u8, runningRoot(), root);
                if (server_changed) {
                    manual_stop = false;
                    unavailable_server = "";
                }
                if (!manual_stop and (server_changed or s.lsp.status == .off)) {
                    if (!std.mem.eql(u8, unavailable_server, spec.name)) {
                        if (StdioTransport.commandExists(spec.command[0])) {
                            stopCurrent(s);
                            running_server = spec.name;
                            setRunningRoot(root);
                            s.lsp.startServer(alloc, root);
                        } else {
                            if (running_server.len > 0) stopCurrent(s);
                            unavailable_server = spec.name;
                        }
                    }
                }
            }
        }
    }

    // 4. Synchronize open tabs with the ready language server.
    if (s.lsp.status == .ready and running_server.len > 0) {
        syncDocuments(s, g);
    }
}

/// Sends `textDocument/didSave` for a saved file if it belongs to the active server.
/// When `revision` is supplied, flushes any pending `didOpen`/`didChange` first so
/// the server's in-memory text matches the bytes written to disk (e.g. format-on-save).
pub fn didSave(s: *AppState, path: []const u8, text: []const u8) void {
    didSaveVersioned(s, path, text, null);
}

pub fn didSaveVersioned(s: *AppState, path: []const u8, text: []const u8, revision: ?u64) void {
    if (s.lsp.status != .ready or running_server.len == 0 or path.len == 0) return;
    const lang = lsp.languageForFile(path);
    const spec = lang.server orelse return;
    if (!std.mem.eql(u8, spec.name, running_server)) return;
    var canon_buf: [std.fs.max_path_bytes]u8 = undefined;
    const canon = lsp.normalizePath(&canon_buf, path);
    if (canon.len == 0) return;
    if (revision) |rev| {
        if (findDoc(canon)) |doc| {
            if (rev != doc.revision) {
                doc.version += 1;
                doc.revision = rev;
                s.lsp.didChange(alloc, canon, doc.version, text);
            }
        } else if (doc_count < docs.len) {
            var doc = &docs[doc_count];
            doc.setPath(canon);
            doc.version = 1;
            doc.revision = rev;
            doc_count += 1;
            s.lsp.didOpen(alloc, canon, lang.id, doc.version, text);
        }
    }
    s.lsp.didSave(alloc, canon, text);
}

/// Routes an incoming JSON-RPC response to any matching pending feature slot.
fn routeFeatureResponse(m: []const u8) bool {
    var any_pending = false;
    for (slots) |slot| if (slot.pending_id != null) {
        any_pending = true;
        break;
    };
    if (!any_pending) return false;
    const resp_id = (protocol.parseResponseId(alloc, m) catch null) orelse return false;
    for (&slots) |*slot| {
        if (slot.pending_id) |want_id| {
            if (resp_id == want_id) {
                slot.pending_id = null;
                if (slot.ready_json) |old| alloc.free(old);
                slot.ready_json = alloc.dupe(u8, m) catch null;
                slot.ready_id = resp_id;
                return true;
            }
        }
    }
    return false;
}

/// Verifies server readiness & ownership for `path`, flushes any pending
/// `didOpen`/`didChange`, and encodes its `file://` URI into `uri_buf`.
fn prepareDocumentUri(
    s: *AppState,
    path: []const u8,
    text: []const u8,
    revision: u64,
    uri_buf: []u8,
) ?[]const u8 {
    if (s.lsp.status != .ready or running_server.len == 0 or path.len == 0) return null;
    const lang = lsp.languageForFile(path);
    const spec = lang.server orelse return null;
    if (!std.mem.eql(u8, spec.name, running_server)) return null;

    var canon_buf: [std.fs.max_path_bytes]u8 = undefined;
    const canon = lsp.normalizePath(&canon_buf, path);
    if (canon.len == 0) return null;

    if (findDoc(canon)) |doc| {
        if (revision != doc.revision) {
            doc.version += 1;
            doc.revision = revision;
            s.lsp.didChange(alloc, canon, doc.version, text);
        }
    } else if (doc_count < docs.len) {
        var doc = &docs[doc_count];
        doc.setPath(canon);
        doc.version = 1;
        doc.revision = revision;
        doc_count += 1;
        s.lsp.didOpen(alloc, canon, lang.id, doc.version, text);
    }

    return protocol.fileUri(uri_buf, canon);
}

fn sendFeatureRequest(s: *AppState, kind: RequestKind, id: u64, framed: []const u8) ?u64 {
    if (!s.lsp.sendRaw(framed)) return null;
    slots[@intFromEnum(kind)].pending_id = id;
    return id;
}

/// Flushes any pending `didOpen`/`didChange` for `path`, then sends a framed
/// `textDocument/completion` request at `pos`.
pub fn requestCompletion(
    s: *AppState,
    path: []const u8,
    text: []const u8,
    revision: u64,
    pos: protocol.Position,
    trigger_kind: features.TriggerKind,
    trigger_char: ?u8,
) ?u64 {
    if (!s.lsp.capabilities.completion) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeCompletionContext(alloc, id, uri, pos, trigger_kind, trigger_char) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .completion, id, msg);
}

pub fn requestHover(s: *AppState, path: []const u8, text: []const u8, revision: u64, pos: protocol.Position) ?u64 {
    if (!s.lsp.capabilities.hover) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeHover(alloc, id, uri, pos) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .hover, id, msg);
}

pub fn requestDefinition(s: *AppState, path: []const u8, text: []const u8, revision: u64, pos: protocol.Position) ?u64 {
    if (!s.lsp.capabilities.definition) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeDefinition(alloc, id, uri, pos) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .definition, id, msg);
}

pub fn requestReferences(s: *AppState, path: []const u8, text: []const u8, revision: u64, pos: protocol.Position) ?u64 {
    if (!s.lsp.capabilities.references) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeReferences(alloc, id, uri, pos, true) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .references, id, msg);
}

pub fn requestFormatting(s: *AppState, path: []const u8, text: []const u8, revision: u64, tab_size: u32, insert_spaces: bool) ?u64 {
    if (!s.lsp.capabilities.formatting) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeFormatting(alloc, id, uri, tab_size, insert_spaces) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .formatting, id, msg);
}

pub fn requestRename(s: *AppState, path: []const u8, text: []const u8, revision: u64, pos: protocol.Position, new_name: []const u8) ?u64 {
    if (!s.lsp.capabilities.rename or new_name.len == 0) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeRename(alloc, id, uri, pos, new_name) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .rename, id, msg);
}

pub fn requestCodeAction(s: *AppState, path: []const u8, text: []const u8, revision: u64, range: protocol.Range, diag: ?*const protocol.Diagnostic) ?u64 {
    if (!s.lsp.capabilities.code_action) return null;
    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = prepareDocumentUri(s, path, text, revision, &uri_buf) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeCodeAction(alloc, id, uri, range, diag) catch return null;
    defer alloc.free(msg);
    return sendFeatureRequest(s, .code_action, id, msg);
}

/// Drops any in-flight or unread response for `kind`.
pub fn cancelRequest(kind: RequestKind) void {
    var slot = &slots[@intFromEnum(kind)];
    slot.pending_id = null;
    if (slot.ready_json) |old| {
        alloc.free(old);
        slot.ready_json = null;
    }
    slot.ready_id = 0;
}

pub fn cancelAllRequests() void {
    inline for (std.enums.values(RequestKind)) |k| cancelRequest(k);
}

/// Takes the latest completed JSON-RPC response payload for `kind`. Caller owns `json`.
pub fn takeResponse(kind: RequestKind) ?ResponsePayload {
    var slot = &slots[@intFromEnum(kind)];
    const json = slot.ready_json orelse return null;
    const id = slot.ready_id;
    slot.ready_json = null;
    slot.ready_id = 0;
    return .{ .request_id = id, .json = json };
}

pub fn cancelCompletion() void {
    cancelRequest(.completion);
}

pub fn takeCompletionResponse() ?CompletionPayload {
    return takeResponse(.completion);
}

/// Whether the user has LSP enabled globally (persisted in `Settings.lsp_enabled`).
pub fn isEnabled(s: *const AppState) bool {
    return s.settings.lsp_enabled;
}

/// Applies changes to `s.settings.lsp_enabled` or `s.settings.lsp_disabled_servers` immediately.
pub fn applySettings(s: *AppState, g: *gooey.Window) void {
    if (!s.settings.lsp_enabled) {
        stop(s);
        s.autocomplete.open = false;
        s.problems.open = false;
        g.requestRender();
        return;
    }
    if (running_server.len > 0 and !s.settings.lspServerEnabled(running_server)) {
        stopCurrent(s);
        s.autocomplete.open = false;
        s.problems.open = false;
        g.requestRender();
        return;
    }
    manual_stop = false;
    unavailable_server = "";
    sync(s, g);
    g.requestRender();
}

/// Footer click / command palette: 1-click master LSP toggle (or restarts if `.err`).
pub fn toggleCommand(s: *AppState, g: *gooey.Window) void {
    if (s.settings.lsp_enabled and s.lsp.status == .err) {
        restartCommand(s, g);
    } else if (s.settings.lsp_enabled) {
        stopCommand(s, g);
    } else {
        restartCommand(s, g);
    }
}

/// Command palette: stops the running server and persists LSP off until toggled back on.
pub fn stopCommand(s: *AppState, g: *gooey.Window) void {
    s.settings.lsp_enabled = false;
    store.save(g.io, Settings.file, s.settings);
    stop(s);
    s.autocomplete.open = false;
    s.problems.open = false;
    settings_window.requestRender();
    g.requestRender();
}

/// Command palette: enables and restarts the language server for the currently active file.
pub fn restartCommand(s: *AppState, g: *gooey.Window) void {
    s.settings.lsp_enabled = true;
    store.save(g.io, Settings.file, s.settings);
    manual_stop = false;
    unavailable_server = "";
    stopCurrent(s);
    sync(s, g);
    settings_window.requestRender();
    g.requestRender();
}

/// Stops any active server (used on folder switch or app shutdown).
pub fn stop(s: *AppState) void {
    manual_stop = true;
    stopCurrent(s);
}

/// Resets LSP state when switching folders so the next opened file starts cleanly in the new root.
pub fn onWorkspaceChanged(s: *AppState) void {
    manual_stop = false;
    unavailable_server = "";
    stopCurrent(s);
}

fn stopCurrent(s: *AppState) void {
    cancelAllRequests();
    s.lsp.stop();
    s.lsp.clearAllDiagnostics();
    running_server = "";
    running_root_len = 0;
    doc_count = 0;
}

fn workspaceRoot(s: *const AppState, active_path: []const u8) []const u8 {
    if (!s.noFolder() and s.tree.node_count > 0) return s.paths[0];
    return std.fs.path.dirname(active_path) orelse "";
}

fn syncDocuments(s: *AppState, g: *gooey.Window) void {
    for (s.tabs.items()) |*t| {
        if (t.node == tabs.untitled or t.node >= s.tree.node_count or t.placeholder.len > 0) continue;
        const raw_path = s.paths[t.node];
        if (raw_path.len == 0) continue;
        var canon_buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = lsp.normalizePath(&canon_buf, raw_path);
        if (path.len == 0) continue;
        const lang = lsp.languageForFile(s.tabName(t));
        const spec = lang.server orelse continue;
        if (!std.mem.eql(u8, spec.name, running_server)) continue;

        const ce = tabs.editor(g, t.id());
        const live = ce != null and t.pending == null;
        const text: []const u8 = if (live) ce.?.getText() else t.source;
        const rev: u64 = if (live) ce.?.text_area.revision else 0;

        if (findDoc(path)) |doc| {
            if (live and rev != doc.revision) {
                doc.version += 1;
                doc.revision = rev;
                s.lsp.didChange(alloc, path, doc.version, text);
            }
        } else if (doc_count < docs.len) {
            var doc = &docs[doc_count];
            doc.setPath(path);
            doc.version = 1;
            doc.revision = rev;
            doc_count += 1;
            s.lsp.didOpen(alloc, path, lang.id, doc.version, text);
        }
    }

    var i: usize = 0;
    while (i < doc_count) {
        if (!tabHasPath(s, docs[i].path())) {
            s.lsp.didClose(alloc, docs[i].path());
            s.lsp.clearDiagnostics(docs[i].path());
            removeDocAt(i);
        } else {
            i += 1;
        }
    }
}

fn findDoc(path: []const u8) ?*OpenDoc {
    for (docs[0..doc_count]) |*d| {
        if (std.mem.eql(u8, d.path(), path)) return d;
    }
    return null;
}

fn tabHasPath(s: *AppState, path: []const u8) bool {
    for (s.tabs.items()) |*t| {
        if (t.node == tabs.untitled or t.node >= s.tree.node_count) continue;
        var canon_buf: [std.fs.max_path_bytes]u8 = undefined;
        const tab_path = lsp.normalizePath(&canon_buf, s.paths[t.node]);
        if (std.mem.eql(u8, tab_path, path)) return true;
    }
    return false;
}

fn removeDocAt(index: usize) void {
    if (index >= doc_count) return;
    if (index + 1 < doc_count) {
        std.mem.copyForwards(OpenDoc, docs[index .. doc_count - 1], docs[index + 1 .. doc_count]);
    }
    doc_count -= 1;
}

test "workspaceRoot prefers opened folder and falls back to file dirname" {
    var s = AppState{};
    s.root = "";
    try std.testing.expectEqualStrings("/tmp/demo", workspaceRoot(&s, "/tmp/demo/Main.java"));

    const root_node = s.add(null, "proj", "/work/proj", true).?;
    _ = root_node;
    s.root = "/work/proj";
    try std.testing.expectEqualStrings("/work/proj", workspaceRoot(&s, "/work/proj/src/Main.java"));
}

test "multi-feature response routing isolates request kinds and supports cancellation" {
    cancelAllRequests();
    defer cancelAllRequests();

    slots[@intFromEnum(RequestKind.completion)].pending_id = 10;
    slots[@intFromEnum(RequestKind.hover)].pending_id = 11;
    slots[@intFromEnum(RequestKind.definition)].pending_id = 12;

    // Unrelated notification is not swallowed by feature router.
    try std.testing.expect(!routeFeatureResponse("{\"jsonrpc\":\"2.0\",\"method\":\"window/logMessage\",\"params\":{}}"));

    // Responses route to their exact matching feature slot regardless of arrival order.
    try std.testing.expect(routeFeatureResponse("{\"jsonrpc\":\"2.0\",\"id\":12,\"result\":[]}"));
    try std.testing.expect(routeFeatureResponse("{\"jsonrpc\":\"2.0\",\"id\":10,\"result\":{\"items\":[]}}"));
    try std.testing.expect(routeFeatureResponse("{\"jsonrpc\":\"2.0\",\"id\":11,\"result\":{\"contents\":\"int x\"}}"));

    var c_resp = takeCompletionResponse().?;
    defer c_resp.deinit();
    try std.testing.expectEqual(@as(u64, 10), c_resp.request_id);

    var h_resp = takeResponse(.hover).?;
    defer h_resp.deinit();
    try std.testing.expectEqual(@as(u64, 11), h_resp.request_id);

    var d_resp = takeResponse(.definition).?;
    defer d_resp.deinit();
    try std.testing.expectEqual(@as(u64, 12), d_resp.request_id);

    // Taking clears the slot cleanly.
    try std.testing.expectEqual(@as(?ResponsePayload, null), takeResponse(.hover));
}
