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
    completion_triggers: [16]u8 = undefined,
    completion_trigger_count: u8 = 0,
    definition: bool = false,
    references: bool = false,
    formatting: bool = false,
    diagnostics: bool = false,
    rename: bool = false,
    code_action: bool = false,

    pub fn isCompletionTrigger(self: Capabilities, ch: u8) bool {
        if (!self.completion) return false;
        if (self.completion_trigger_count == 0) {
            return ch == '.' or ch == ':';
        }
        for (self.completion_triggers[0..self.completion_trigger_count]) |t| {
            if (t == ch) return true;
        }
        return false;
    }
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

pub const max_file_diagnostics: usize = 64;

/// One parsed LSP diagnostic with 0-based start/end position, optional code, and message.
pub const Diagnostic = struct {
    line: u32 = 0,
    character: u32 = 0,
    end_line: u32 = 0,
    end_character: u32 = 0,
    severity: Severity = .err,
    code_buf: [48]u8 = undefined,
    code_len: usize = 0,
    source_buf: [32]u8 = undefined,
    source_len: usize = 0,
    msg_buf: [160]u8 = undefined,
    msg_len: usize = 0,

    pub fn code(self: *const Diagnostic) []const u8 {
        return self.code_buf[0..self.code_len];
    }

    pub fn source(self: *const Diagnostic) []const u8 {
        return self.source_buf[0..self.source_len];
    }

    pub fn message(self: *const Diagnostic) []const u8 {
        return self.msg_buf[0..self.msg_len];
    }

    pub fn setMessage(self: *Diagnostic, raw: []const u8) void {
        var out: usize = 0;
        var prev_space = true;
        for (raw) |ch| {
            if (out >= self.msg_buf.len) break;
            if (ch == '\r' or ch == '\n' or ch == '\t' or ch == ' ') {
                if (!prev_space) {
                    self.msg_buf[out] = ' ';
                    out += 1;
                    prev_space = true;
                }
            } else {
                self.msg_buf[out] = ch;
                out += 1;
                prev_space = false;
            }
        }
        while (out > 0 and self.msg_buf[out - 1] == ' ') out -= 1;
        self.msg_len = out;
    }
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
    const Folder = struct { uri: []const u8, name: []const u8 };
    var one_folder: [1]Folder = undefined;
    const workspace_folders: ?[]const Folder = if (root_uri) |uri| blk: {
        const name = std.fs.path.basename(uri);
        one_folder[0] = .{ .uri = uri, .name = if (name.len > 0) name else "workspace" };
        break :blk one_folder[0..1];
    } else null;

    const payload = try std.json.Stringify.valueAlloc(allocator, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "initialize",
        .params = .{
            .processId = @as(?i32, null),
            .rootUri = root_uri,
            .workspaceFolders = workspace_folders,
            .clientInfo = .{ .name = "Zikky", .version = "0.0.4" },
            .capabilities = .{
                .workspace = .{
                    .workspaceFolders = true,
                    .configuration = false,
                },
                .window = .{
                    .workDoneProgress = false,
                },
                .textDocument = .{
                    .synchronization = .{ .didSave = true },
                    .publishDiagnostics = .{ .relatedInformation = false },
                    .hover = .{ .contentFormat = &.{ "markdown", "plaintext" } },
                    .completion = .{ .completionItem = .{
                        .snippetSupport = false,
                        .documentationFormat = &.{ "markdown", "plaintext" },
                    } },
                    .definition = .{ .linkSupport = true },
                    .references = .{ .dynamicRegistration = false },
                    .formatting = .{ .dynamicRegistration = false },
                    .rename = .{ .prepareSupport = false },
                    .codeAction = .{
                        .codeActionLiteralSupport = .{
                            .codeActionKind = .{ .valueSet = &.{ "quickfix", "refactor", "source" } },
                        },
                    },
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

/// Builds a framed JSON-RPC `textDocument/didSave` notification.
pub fn encodeDidSave(allocator: std.mem.Allocator, uri: []const u8, text: ?[]const u8) ![]u8 {
    const payload = if (text) |body|
        try std.json.Stringify.valueAlloc(allocator, .{
            .jsonrpc = "2.0",
            .method = "textDocument/didSave",
            .params = .{
                .textDocument = .{ .uri = uri },
                .text = body,
            },
        }, .{})
    else
        try std.json.Stringify.valueAlloc(allocator, .{
            .jsonrpc = "2.0",
            .method = "textDocument/didSave",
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

/// Builds a framed JSON-RPC `exit` notification.
pub fn encodeExit(allocator: std.mem.Allocator) ![]u8 {
    return encodeFrame(allocator, "{\"jsonrpc\":\"2.0\",\"method\":\"exit\",\"params\":null}");
}

/// Builds a framed JSON-RPC response for a server-to-client request (`raw_id` is already JSON-encoded).
pub fn encodeResponse(allocator: std.mem.Allocator, raw_id: []const u8, result_json: []const u8) ![]u8 {
    const payload = try std.fmt.allocPrint(allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ raw_id, result_json });
    defer allocator.free(payload);
    return encodeFrame(allocator, payload);
}

pub const ServerRequest = struct {
    id_buf: [64]u8 = undefined,
    id_len: usize = 0,
    method_buf: [128]u8 = undefined,
    method_len: usize = 0,

    pub fn rawId(self: *const ServerRequest) []const u8 {
        return self.id_buf[0..self.id_len];
    }

    pub fn method(self: *const ServerRequest) []const u8 {
        return self.method_buf[0..self.method_len];
    }
};

pub const LanguageStatus = struct {
    type_buf: [64]u8 = undefined,
    type_len: usize = 0,
    msg_buf: [128]u8 = undefined,
    msg_len: usize = 0,

    pub fn kind(self: *const LanguageStatus) []const u8 {
        return self.type_buf[0..self.type_len];
    }

    pub fn message(self: *const LanguageStatus) []const u8 {
        return self.msg_buf[0..self.msg_len];
    }
};

pub const PublishedDiagnostics = struct {
    uri_buf: [std.fs.max_path_bytes]u8 = undefined,
    uri_len: usize = 0,
    summary: DiagnosticsSummary = .{},
    items: [max_file_diagnostics]Diagnostic = undefined,
    item_count: usize = 0,

    pub fn uri(self: *const PublishedDiagnostics) []const u8 {
        return self.uri_buf[0..self.uri_len];
    }

    pub fn diagnostics(self: *const PublishedDiagnostics) []const Diagnostic {
        return self.items[0..self.item_count];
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
    if (caps.get("completionProvider")) |cp| if (cp == .object) {
        if (cp.object.get("triggerCharacters")) |tcv| if (tcv == .array) {
            for (tcv.array.items) |item| {
                if (out.completion_trigger_count >= out.completion_triggers.len) break;
                if (item == .string and item.string.len == 1) {
                    out.completion_triggers[out.completion_trigger_count] = item.string[0];
                    out.completion_trigger_count += 1;
                }
            }
        };
    };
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
                const sev = Severity.fromInt(sev_int);
                out.summary.add(sev);

                var diag = Diagnostic{ .severity = sev };
                if (item.object.get("range")) |rv| if (rv == .object) {
                    if (rv.object.get("start")) |sv| if (sv == .object) {
                        if (sv.object.get("line")) |lv| if (lv == .integer and lv.integer >= 0) {
                            diag.line = @intCast(lv.integer);
                        };
                        if (sv.object.get("character")) |cv| if (cv == .integer and cv.integer >= 0) {
                            diag.character = @intCast(cv.integer);
                        };
                    };
                    diag.end_line = diag.line;
                    diag.end_character = diag.character;
                    if (rv.object.get("end")) |ev| if (ev == .object) {
                        if (ev.object.get("line")) |lv| if (lv == .integer and lv.integer >= 0) {
                            diag.end_line = @intCast(lv.integer);
                        };
                        if (ev.object.get("character")) |cv| if (cv == .integer and cv.integer >= 0) {
                            diag.end_character = @intCast(cv.integer);
                        };
                    };
                };
                if (item.object.get("code")) |cv| {
                    switch (cv) {
                        .string => |cs| {
                            diag.code_len = @min(cs.len, diag.code_buf.len);
                            @memcpy(diag.code_buf[0..diag.code_len], cs[0..diag.code_len]);
                        },
                        .integer => |ci| {
                            const formatted = std.fmt.bufPrint(&diag.code_buf, "{d}", .{ci}) catch "";
                            diag.code_len = formatted.len;
                        },
                        else => {},
                    }
                }
                if (item.object.get("source")) |sv| if (sv == .string) {
                    diag.source_len = @min(sv.string.len, diag.source_buf.len);
                    @memcpy(diag.source_buf[0..diag.source_len], sv.string[0..diag.source_len]);
                };
                if (item.object.get("message")) |mv| if (mv == .string) {
                    diag.setMessage(mv.string);
                };

                if (out.item_count < max_file_diagnostics) {
                    out.items[out.item_count] = diag;
                    out.item_count += 1;
                } else {
                    // Replace the lowest-priority stored diagnostic if this one is more severe.
                    var worst_idx: ?usize = null;
                    var worst_sev: u8 = @intFromEnum(sev);
                    for (out.items[0..out.item_count], 0..) |stored, idx| {
                        const s_val = @intFromEnum(stored.severity);
                        if (s_val > worst_sev) {
                            worst_sev = s_val;
                            worst_idx = idx;
                        }
                    }
                    if (worst_idx) |idx| out.items[idx] = diag;
                }
            }
        }
    }
    return out;
}

/// Converts a UTF-8 byte offset into an LSP 0-based `(line, UTF-16 character)` position.
pub fn byteOffsetToPosition(text: []const u8, byte_offset: usize) Position {
    const clamped = @min(byte_offset, text.len);
    var line: u32 = 0;
    var line_start: usize = 0;
    var i: usize = 0;
    while (i < clamped) : (i += 1) {
        if (text[i] == '\n') {
            line += 1;
            line_start = i + 1;
        }
    }
    var utf16_col: u32 = 0;
    var j = line_start;
    while (j < clamped) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[j]) catch 1;
        if (j + seq_len > clamped) break;
        const cp = std.unicode.utf8Decode(text[j .. j + seq_len]) catch {
            utf16_col += 1;
            j += 1;
            continue;
        };
        utf16_col += if (cp >= 0x10000) 2 else 1;
        j += seq_len;
    }
    return .{ .line = line, .character = utf16_col };
}

/// Converts an LSP 0-based `(line, UTF-16 character)` position into a UTF-8 byte offset.
pub fn positionToByteOffset(text: []const u8, pos: Position) usize {
    var line: u32 = 0;
    var i: usize = 0;
    while (i < text.len and line < pos.line) : (i += 1) {
        if (text[i] == '\n') line += 1;
    }
    if (line < pos.line) return text.len;
    var utf16_col: u32 = 0;
    while (i < text.len and text[i] != '\n' and text[i] != '\r' and utf16_col < pos.character) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        if (i + seq_len > text.len) break;
        const cp = std.unicode.utf8Decode(text[i .. i + seq_len]) catch {
            utf16_col += 1;
            i += 1;
            continue;
        };
        utf16_col += if (cp >= 0x10000) 2 else 1;
        i += seq_len;
    }
    return i;
}

/// Returns the numeric JSON-RPC `id` if `json_bytes` is a response (no `method`, has `id`).
pub fn parseResponseId(allocator: std.mem.Allocator, json_bytes: []const u8) !?u64 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    if (root.get("method") != null) return null;
    const id_val = root.get("id") orelse return null;
    return switch (id_val) {
        .integer => |n| if (n >= 0) @intCast(n) else null,
        else => null,
    };
}

/// Parses a server-to-client JSON-RPC request (messages carrying both `id` and `method`).
pub fn parseServerRequest(allocator: std.mem.Allocator, json_bytes: []const u8) !?ServerRequest {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const id_val = root.get("id") orelse return null;
    if (id_val == .null) return null;
    const method_val = root.get("method") orelse return null;
    const method_str = switch (method_val) {
        .string => |s| s,
        else => return null,
    };
    const encoded_id = try std.json.Stringify.valueAlloc(allocator, id_val, .{});
    defer allocator.free(encoded_id);
    if (encoded_id.len == 0 or encoded_id.len > 64) return null;

    var out = ServerRequest{};
    out.id_len = encoded_id.len;
    @memcpy(out.id_buf[0..out.id_len], encoded_id);
    out.method_len = @min(method_str.len, out.method_buf.len);
    @memcpy(out.method_buf[0..out.method_len], method_str[0..out.method_len]);
    return out;
}

/// Parses JDTLS's `language/status` notification (`type` + `message`).
pub fn parseLanguageStatus(allocator: std.mem.Allocator, json_bytes: []const u8) !?LanguageStatus {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_bytes, .{});
    defer parsed.deinit();
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const method_val = root.get("method") orelse return null;
    const method_str = switch (method_val) {
        .string => |s| s,
        else => return null,
    };
    if (!std.mem.eql(u8, method_str, "language/status")) return null;
    const params_val = root.get("params") orelse return null;
    const params = switch (params_val) {
        .object => |o| o,
        else => return null,
    };
    var out = LanguageStatus{};
    if (params.get("type")) |tv| if (tv == .string) {
        out.type_len = @min(tv.string.len, out.type_buf.len);
        @memcpy(out.type_buf[0..out.type_len], tv.string[0..out.type_len]);
    };
    if (params.get("message")) |mv| if (mv == .string) {
        out.msg_len = @min(mv.string.len, out.msg_buf.len);
        @memcpy(out.msg_buf[0..out.msg_len], mv.string[0..out.msg_len]);
    };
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
    // Ensure client capabilities serialize as JSON objects (never empty tuple arrays `[]`, which strict LSP4J/jdtls rejects).
    try std.testing.expect(std.mem.indexOf(u8, frame.body, "\"references\":{") != null);
    try std.testing.expect(std.mem.indexOf(u8, frame.body, "\"formatting\":{") != null);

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
    try std.testing.expect(caps.isCompletionTrigger('.'));
    try std.testing.expect(!caps.isCompletionTrigger(','));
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

    // Individual diagnostic details (line, message) are preserved alongside counts.
    const diags = pub_diag.diagnostics();
    try std.testing.expectEqual(@as(usize, 5), diags.len);
    try std.testing.expectEqualStrings("undeclared identifier", diags[0].message());
    try std.testing.expectEqual(Severity.err, diags[0].severity);
}

test "server request, language status, didSave, and response codecs" {
    const a = std.testing.allocator;

    const req = (try parseServerRequest(a, "{\"jsonrpc\":\"2.0\",\"id\":\"reg-1\",\"method\":\"client/registerCapability\",\"params\":{}}")).?;
    try std.testing.expectEqualStrings("\"reg-1\"", req.rawId());
    try std.testing.expectEqualStrings("client/registerCapability", req.method());

    const resp = try encodeResponse(a, req.rawId(), "null");
    defer a.free(resp);
    const resp_frame = (try nextFrame(resp)).?;
    try std.testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"reg-1\",\"result\":null}", resp_frame.body);

    const num_req = (try parseServerRequest(a, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"workspace/configuration\",\"params\":{}}")).?;
    try std.testing.expectEqualStrings("7", num_req.rawId());

    // Notifications (no id) are not server requests.
    try std.testing.expectEqual(@as(?ServerRequest, null), try parseServerRequest(a, "{\"jsonrpc\":\"2.0\",\"method\":\"window/logMessage\",\"params\":{}}"));

    const st = (try parseLanguageStatus(a, "{\"jsonrpc\":\"2.0\",\"method\":\"language/status\",\"params\":{\"type\":\"ServiceReady\",\"message\":\"ServiceReady\"}}")).?;
    try std.testing.expectEqualStrings("ServiceReady", st.kind());
    try std.testing.expectEqualStrings("ServiceReady", st.message());

    const save_msg = try encodeDidSave(a, "file:///tmp/App.java", "class App {}");
    defer a.free(save_msg);
    const save_frame = (try nextFrame(save_msg)).?;
    try std.testing.expect(std.mem.indexOf(u8, save_frame.body, "\"textDocument/didSave\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, save_frame.body, "class App {}") != null);

    const exit_msg = try encodeExit(a);
    defer a.free(exit_msg);
    const exit_frame = (try nextFrame(exit_msg)).?;
    try std.testing.expect(std.mem.indexOf(u8, exit_frame.body, "\"method\":\"exit\"") != null);
}
