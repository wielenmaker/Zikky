//! LSP JSON-RPC 2.0 framing, capability types, and message codecs.
//! Keeps wire-level serialization and parsing pure and dependency-free so
//! any stdio or in-memory transport can plug in cleanly.

const std = @import("std");

/// Text document synchronization mode advertised by a language server.
pub const SyncKind = enum(u8) {
    none = 0,
    full = 1,
    incremental = 2,
};

/// Server capabilities negotiated during the `initialize` handshake.
pub const Capabilities = struct {
    text_document_sync: SyncKind = .none,
    hover: bool = false,
    completion: bool = false,
    definition: bool = false,
    references: bool = false,
    formatting: bool = false,
    diagnostics: bool = false,
    rename: bool = false,
    code_action: bool = false,
};

/// LSP `DiagnosticSeverity` (1 = Error, 2 = Warning, 3 = Information, 4 = Hint).
pub const Severity = enum(u8) {
    err = 1,
    warning = 2,
    info = 3,
    hint = 4,

    pub fn fromInt(v: i64) Severity {
        return switch (v) {
            1 => .err,
            2 => .warning,
            3 => .info,
            else => .hint,
        };
    }
};

pub const Position = struct {
    line: u32 = 0,
    character: u32 = 0,
};

pub const Range = struct {
    start: Position = .{},
    end: Position = .{},
};

/// Diagnostic counts for one file or across the workspace.
pub const DiagnosticsSummary = struct {
    errors: u32 = 0,
    warnings: u32 = 0,
    info: u32 = 0,
    hints: u32 = 0,

    pub fn add(self: *DiagnosticsSummary, severity: Severity) void {
        switch (severity) {
            .err => self.errors += 1,
            .warning => self.warnings += 1,
            .info => self.info += 1,
            .hint => self.hints += 1,
        }
    }

    pub fn merge(self: *DiagnosticsSummary, other: DiagnosticsSummary) void {
        self.errors += other.errors;
        self.warnings += other.warnings;
        self.info += other.info;
        self.hints += other.hints;
    }

    pub fn total(self: DiagnosticsSummary) u32 {
        return self.errors + self.warnings + self.info + self.hints;
    }

    pub fn hasIssues(self: DiagnosticsSummary) bool {
        return self.errors > 0 or self.warnings > 0;
    }
};

pub const Frame = struct {
    body: []const u8,
    consumed: usize,
};

pub const FrameError = error{
    InvalidHeader,
    MissingContentLength,
    PayloadTooLarge,
};

/// Upper bound on a single LSP message body (16 MiB).
pub const max_frame_bytes: usize = 16 << 20;

/// Wraps a JSON-RPC payload with an LSP `Content-Length` header.
pub fn encodeFrame(allocator: std.mem.Allocator, payload: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "Content-Length: {d}\r\n\r\n{s}", .{ payload.len, payload });
}

/// Extracts the next complete LSP frame from `buf`, or `null` if more bytes are needed.
pub fn nextFrame(buf: []const u8) FrameError!?Frame {
    const header_end = std.mem.indexOf(u8, buf, "\r\n\r\n") orelse return null;
    const headers = buf[0..header_end];
    var content_length: ?usize = null;
    var lines = std.mem.splitSequence(u8, headers, "\r\n");
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.InvalidHeader;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(name, "Content-Length")) {
            const len = std.fmt.parseInt(usize, value, 10) catch return error.InvalidHeader;
            if (len > max_frame_bytes) return error.PayloadTooLarge;
            content_length = len;
        }
    }
    const len = content_length orelse return error.MissingContentLength;
    const body_start = header_end + 4;
    if (buf.len - body_start < len) return null;
    return .{
        .body = buf[body_start .. body_start + len],
        .consumed = body_start + len,
    };
}

/// Encodes a POSIX file path as a `file://` URI, percent-encoding spaces and reserved bytes.
pub fn fileUri(buf: []u8, path: []const u8) ?[]const u8 {
    if (path.len == 0) return null;
    if (std.mem.startsWith(u8, path, "file://")) {
        if (path.len > buf.len) return null;
        @memcpy(buf[0..path.len], path);
        return buf[0..path.len];
    }
    const prefix = "file://";
    var len: usize = 0;
    if (buf.len < prefix.len) return null;
    @memcpy(buf[0..prefix.len], prefix);
    len = prefix.len;
    for (path) |b| {
        if (isUriPathSafe(b)) {
            if (len + 1 > buf.len) return null;
            buf[len] = b;
            len += 1;
        } else {
            if (len + 3 > buf.len) return null;
            const hex = "0123456789ABCDEF";
            buf[len] = '%';
            buf[len + 1] = hex[b >> 4];
            buf[len + 2] = hex[b & 0x0f];
            len += 3;
        }
    }
    return buf[0..len];
}

fn isUriPathSafe(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or switch (b) {
        '/', '-', '_', '.', '~', ':' => true,
        else => false,
    };
}

/// Builds a framed JSON-RPC `initialize` request for `root_uri`.
pub fn encodeInitialize(allocator: std.mem.Allocator, id: u64, root_uri: ?[]const u8) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "initialize",
        .params = .{
            .processId = @as(?i32, null),
            .rootUri = root_uri,
            .clientInfo = .{ .name = "Zikky", .version = "0.0.3" },
            .capabilities = .{
                .textDocument = .{
                    .synchronization = .{ .didSave = true },
                    .publishDiagnostics = .{ .relatedInformation = false },
                    .hover = .{ .contentFormat = &.{"plaintext"} },
                    .completion = .{ .completionItem = .{ .snippetSupport = false } },
                    .definition = .{ .linkSupport = false },
                },
            },
        },
    }, .{});
    defer allocator.free(payload);
    return encodeFrame(allocator, payload);
}

/// Builds a framed JSON-RPC `initialized` notification.
pub fn encodeInitialized(allocator: std.mem.Allocator) ![]u8 {
    return encodeFrame(allocator, "{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}");
}

/// Builds a framed JSON-RPC `textDocument/didOpen` notification.
pub fn encodeDidOpen(allocator: std.mem.Allocator, uri: []const u8, language_id: []const u8, version: i32, text: []const u8) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .jsonrpc = "2.0",
        .method = "textDocument/didOpen",
        .params = .{
            .textDocument = .{
                .uri = uri,
                .languageId = language_id,
                .version = version,
                .text = text,
            },
        },
    }, .{});
    defer allocator.free(payload);
    return encodeFrame(allocator, payload);
}

/// Builds a framed JSON-RPC `textDocument/didChange` full-sync notification.
pub fn encodeDidChange(allocator: std.mem.Allocator, uri: []const u8, version: i32, text: []const u8) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .jsonrpc = "2.0",
        .method = "textDocument/didChange",
        .params = .{
            .textDocument = .{ .uri = uri, .version = version },
            .contentChanges = &.{.{ .text = text }},
        },
    }, .{});
    defer allocator.free(payload);
    return encodeFrame(allocator, payload);
}

/// Builds a framed JSON-RPC `textDocument/didClose` notification.
pub fn encodeDidClose(allocator: std.mem.Allocator, uri: []const u8) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .jsonrpc = "2.0",
        .method = "textDocument/didClose",
        .params = .{
            .textDocument = .{ .uri = uri },
        },
    }, .{});
    defer allocator.free(payload);
    return encodeFrame(allocator, payload);
}

/// Builds a framed JSON-RPC `shutdown` request.
pub fn encodeShutdown(allocator: std.mem.Allocator, id: u64) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "shutdown",
        .params = @as(?u8, null),
    }, .{});
    defer allocator.free(payload);
    return encodeFrame(allocator, payload);
}

pub const PublishedDiagnostics = struct {
    uri_buf: [std.fs.max_path_bytes]u8 = undefined,
    uri_len: usize = 0,
    summary: DiagnosticsSummary = .{},

    pub fn uri(self: *const PublishedDiagnostics) []const u8 {
        return self.uri_buf[0..self.uri_len];
    }
};

/// Parses an LSP `InitializeResult` JSON-RPC response into `Capabilities`.
/// Returns `null` if the JSON is not an initialize response.
pub fn parseInitializeCapabilities(allocator: std.mem.Allocator, json_bytes: []const u8) !?Capabilities {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const result_val = root.get("result") orelse return null;
    const result = switch (result_val) {
        .object => |o| o,
        else => return null,
    };
    const caps_val = result.get("capabilities") orelse return null;
    const caps = switch (caps_val) {
        .object => |o| o,
        else => return null,
    };
    var out = Capabilities{};
    if (caps.get("textDocumentSync")) |sync_val| {
        out.text_document_sync = parseSyncKind(sync_val);
    }
    out.hover = isCapEnabled(caps.get("hoverProvider"));
    out.completion = isCapEnabled(caps.get("completionProvider"));
    out.definition = isCapEnabled(caps.get("definitionProvider"));
    out.references = isCapEnabled(caps.get("referencesProvider"));
    out.formatting = isCapEnabled(caps.get("documentFormattingProvider"));
    out.diagnostics = isCapEnabled(caps.get("diagnosticProvider"));
    out.rename = isCapEnabled(caps.get("renameProvider"));
    out.code_action = isCapEnabled(caps.get("codeActionProvider"));
    return out;
}

/// Parses an LSP `textDocument/publishDiagnostics` notification into a URI and summary.
/// Returns `null` if the JSON is not a publishDiagnostics notification.
pub fn parsePublishDiagnostics(allocator: std.mem.Allocator, json_bytes: []const u8) !?PublishedDiagnostics {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const method_val = root.get("method") orelse return null;
    const method = switch (method_val) {
        .string => |s| s,
        else => return null,
    };
    if (!std.mem.eql(u8, method, "textDocument/publishDiagnostics")) return null;
    const params_val = root.get("params") orelse return null;
    const params = switch (params_val) {
        .object => |o| o,
        else => return null,
    };
    const uri_val = params.get("uri") orelse return null;
    const uri_str = switch (uri_val) {
        .string => |s| s,
        else => return null,
    };
    var out = PublishedDiagnostics{};
    out.uri_len = @min(uri_str.len, out.uri_buf.len);
    @memcpy(out.uri_buf[0..out.uri_len], uri_str[0..out.uri_len]);
    if (params.get("diagnostics")) |diag_val| {
        if (diag_val == .array) {
            for (diag_val.array.items) |item| {
                if (item != .object) continue;
                const sev_int: i64 = if (item.object.get("severity")) |sv| switch (sv) {
                    .integer => |n| n,
                    else => 1,
                } else 1;
                out.summary.add(Severity.fromInt(sev_int));
            }
        }
    }
    return out;
}

fn parseSyncKind(v: std.json.Value) SyncKind {
    const raw: i64 = switch (v) {
        .integer => |n| n,
        .object => |o| if (o.get("change")) |ch| switch (ch) {
            .integer => |n| n,
            else => 0,
        } else 0,
        else => 0,
    };
    return switch (raw) {
        1 => .full,
        2 => .incremental,
        else => .none,
    };
}

fn isCapEnabled(v: ?std.json.Value) bool {
    const val = v orelse return false;
    return switch (val) {
        .bool => |b| b,
        .object => true,
        else => false,
    };
}

test "frame encode and decode including partial and extra headers" {
    const a = std.testing.allocator;
    const framed = try encodeFrame(a, "{\"jsonrpc\":\"2.0\"}");
    defer a.free(framed);
    try std.testing.expectEqualStrings("Content-Length: 17\r\n\r\n{\"jsonrpc\":\"2.0\"}", framed);

    // Partial header or partial body returns null without error.
    try std.testing.expectEqual(@as(?Frame, null), try nextFrame(framed[0..10]));
    try std.testing.expectEqual(@as(?Frame, null), try nextFrame(framed[0 .. framed.len - 1]));

    const f = (try nextFrame(framed)).?;
    try std.testing.expectEqualStrings("{\"jsonrpc\":\"2.0\"}", f.body);
    try std.testing.expectEqual(framed.len, f.consumed);

    // Extra header and case-insensitive Content-Length.
    const with_type = "content-length: 4\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\ntestEXTRA";
    const f2 = (try nextFrame(with_type)).?;
    try std.testing.expectEqualStrings("test", f2.body);
    try std.testing.expectEqualStrings("EXTRA", with_type[f2.consumed..]);

    // Missing or malformed headers return errors.
    try std.testing.expectError(error.MissingContentLength, nextFrame("X-Foo: 1\r\n\r\n"));
    try std.testing.expectError(error.InvalidHeader, nextFrame("Content-Length: nope\r\n\r\n"));
}

test "initialize request and capability parsing" {
    const a = std.testing.allocator;
    const req = try encodeInitialize(a, 1, "file:///tmp/project");
    defer a.free(req);
    const frame = (try nextFrame(req)).?;
    try std.testing.expect(std.mem.indexOf(u8, frame.body, "\"method\":\"initialize\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame.body, "\"rootUri\":\"file:///tmp/project\"") != null);

    const resp =
        \\{"jsonrpc":"2.0","id":1,"result":{"capabilities":{
        \\  "textDocumentSync":{"openClose":true,"change":2},
        \\  "hoverProvider":true,
        \\  "completionProvider":{"triggerCharacters":["."]},
        \\  "definitionProvider":true,
        \\  "referencesProvider":false,
        \\  "documentFormattingProvider":true,
        \\  "renameProvider":{"prepareProvider":true}
        \\}}}
    ;
    const caps = (try parseInitializeCapabilities(a, resp)).?;
    try std.testing.expectEqual(SyncKind.incremental, caps.text_document_sync);
    try std.testing.expect(caps.hover);
    try std.testing.expect(caps.completion);
    try std.testing.expect(caps.definition);
    try std.testing.expect(!caps.references);
    try std.testing.expect(caps.formatting);
    try std.testing.expect(caps.rename);
    try std.testing.expect(!caps.code_action);
}

test "publishDiagnostics parsing and fileUri" {
    const a = std.testing.allocator;
    const msg =
        \\{"jsonrpc":"2.0","method":"textDocument/publishDiagnostics","params":{
        \\  "uri":"file:///Users/dev/app/main.zig",
        \\  "diagnostics":[
        \\    {"severity":1,"message":"undeclared identifier"},
        \\    {"severity":1,"message":"type mismatch"},
        \\    {"severity":2,"message":"unused local variable"},
        \\    {"severity":3,"message":"note"},
        \\    {"severity":4,"message":"hint"}
        \\  ]
        \\}}
    ;
    const pub_diag = (try parsePublishDiagnostics(a, msg)).?;
    try std.testing.expectEqualStrings("file:///Users/dev/app/main.zig", pub_diag.uri());
    try std.testing.expectEqual(@as(u32, 2), pub_diag.summary.errors);
    try std.testing.expectEqual(@as(u32, 1), pub_diag.summary.warnings);
    try std.testing.expectEqual(@as(u32, 1), pub_diag.summary.info);
    try std.testing.expectEqual(@as(u32, 1), pub_diag.summary.hints);
    try std.testing.expectEqual(@as(u32, 5), pub_diag.summary.total());
    try std.testing.expect(pub_diag.summary.hasIssues());

    var uri_buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("file:///tmp/my%20file.zig", fileUri(&uri_buf, "/tmp/my file.zig").?);
    try std.testing.expectEqualStrings("file:///already/uri.zig", fileUri(&uri_buf, "file:///already/uri.zig").?);
    try std.testing.expectEqual(@as(?[]const u8, null), fileUri(&uri_buf, ""));
}
