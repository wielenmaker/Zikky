//! Live LSP backend coordinator: attaches `StdioTransport` to `AppState.lsp`,
//! auto-starts installed language servers for the active file's language and
//! workspace, drains incoming JSON-RPC messages on render ticks, and keeps
//! open/edited/saved/closed tabs synchronized with the server.

const std = @import("std");
const gooey = @import("gooey");
const AppState = @import("../state.zig").AppState;
const tabs = @import("../editor/tabs.zig");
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

var pending_completion_id: ?u64 = null;
var ready_completion_id: u64 = 0;
var ready_completion_json: ?[]u8 = null;

pub const CompletionPayload = struct {
    request_id: u64,
    json: []u8,

    pub fn deinit(self: *CompletionPayload) void {
        alloc.free(self.json);
        self.json = &.{};
    }
};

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
        if (pending_completion_id) |want_id| {
            if (protocol.parseResponseId(alloc, m) catch null) |resp_id| {
                if (resp_id == want_id) {
                    pending_completion_id = null;
                    if (ready_completion_json) |old| alloc.free(old);
                    ready_completion_json = alloc.dupe(u8, m) catch null;
                    ready_completion_id = resp_id;
                    continue;
                }
            }
        }
        s.lsp.handleMessage(alloc, m);
    }

    // 2. Detect unexpected child exit so status never hangs in `.starting`/`.ready`.
    if (tr.exited.load(.acquire) and (s.lsp.status == .starting or s.lsp.status == .ready)) {
        s.lsp.markError("Exited");
        doc_count = 0;
        manual_stop = true;
    }

    // 3. Auto-start (or switch) the server for the active real file when installed.
    const active_path = s.lsp.activePath();
    if (active_path.len > 0) {
        if (lsp.serverForLanguage(s.lsp.language_id)) |spec| {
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

    // 4. Synchronize open tabs with the ready language server.
    if (s.lsp.status == .ready and running_server.len > 0) {
        syncDocuments(s, g);
    }
}

/// Sends `textDocument/didSave` for a saved file if it belongs to the active server.
pub fn didSave(s: *AppState, path: []const u8, text: []const u8) void {
    if (s.lsp.status != .ready or running_server.len == 0 or path.len == 0) return;
    const lang = lsp.languageForFile(path);
    const spec = lang.server orelse return;
    if (!std.mem.eql(u8, spec.name, running_server)) return;
    var canon_buf: [std.fs.max_path_bytes]u8 = undefined;
    const canon = lsp.normalizePath(&canon_buf, path);
    s.lsp.didSave(alloc, canon, text);
}

/// Flushes any pending `didOpen`/`didChange` for `path`, then sends a framed
/// `textDocument/completion` request at `pos`. Returns the JSON-RPC request ID,
/// or `null` if no ready server supports completion for `path`.
pub fn requestCompletion(
    s: *AppState,
    path: []const u8,
    text: []const u8,
    revision: u64,
    pos: protocol.Position,
    trigger_kind: features.TriggerKind,
    trigger_char: ?u8,
) ?u64 {
    if (s.lsp.status != .ready or !s.lsp.capabilities.completion or running_server.len == 0 or path.len == 0) return null;
    const lang = lsp.languageForFile(path);
    const spec = lang.server orelse return null;
    if (!std.mem.eql(u8, spec.name, running_server)) return null;

    var canon_buf: [std.fs.max_path_bytes]u8 = undefined;
    const canon = lsp.normalizePath(&canon_buf, path);
    if (canon.len == 0) return null;

    // Ensure the server sees the exact latest document text before completing.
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

    var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
    const uri = protocol.fileUri(&uri_buf, canon) orelse return null;
    const id = s.lsp.nextRequestId();
    const msg = features.encodeCompletionContext(alloc, id, uri, pos, trigger_kind, trigger_char) catch return null;
    defer alloc.free(msg);
    if (!s.lsp.sendRaw(msg)) return null;

    pending_completion_id = id;
    return id;
}

/// Drops any in-flight or unread completion response.
pub fn cancelCompletion() void {
    pending_completion_id = null;
    if (ready_completion_json) |old| {
        alloc.free(old);
        ready_completion_json = null;
    }
    ready_completion_id = 0;
}

/// Takes the latest completed JSON-RPC response payload, if any. Caller owns `json`.
pub fn takeCompletionResponse() ?CompletionPayload {
    const json = ready_completion_json orelse return null;
    const id = ready_completion_id;
    ready_completion_json = null;
    ready_completion_id = 0;
    return .{ .request_id = id, .json = json };
}

/// Command palette: stops the running server and clears diagnostics until restarted or another server is opened.
pub fn stopCommand(s: *AppState, g: *gooey.Window) void {
    stop(s);
    g.requestRender();
}

/// Command palette: restarts the language server for the currently active file.
pub fn restartCommand(s: *AppState, g: *gooey.Window) void {
    manual_stop = false;
    unavailable_server = "";
    stopCurrent(s);
    sync(s, g);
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
    cancelCompletion();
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
