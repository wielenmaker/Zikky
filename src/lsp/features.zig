//! LSP feature request/response codecs (hover, completion, definition, references,
//! formatting, rename, code actions) and TextEdit / WorkspaceEdit application.

const std = @import("std");
const protocol = @import("protocol.zig");

pub const Position = protocol.Position;
pub const Range = protocol.Range;

pub const max_completion_items: usize = 128;
pub const max_locations: usize = 32;

pub const HoverInfo = struct {
    text_buf: [1024]u8 = undefined,
    text_len: usize = 0,

    pub fn text(self: *const HoverInfo) []const u8 {
        return self.text_buf[0..self.text_len];
    }
};

/// Official LSP 3.17 CompletionItemKind values (1...25), plus `.other` (0) fallback.
pub const CompletionKind = enum(u8) {
    other = 0,
    text = 1,
    method = 2,
    function = 3,
    constructor = 4,
    field = 5,
    variable = 6,
    class = 7,
    interface = 8,
    module = 9,
    property = 10,
    unit = 11,
    value = 12,
    enum_type = 13,
    keyword = 14,
    snippet = 15,
    color = 16,
    file = 17,
    reference = 18,
    folder = 19,
    enum_member = 20,
    constant = 21,
    struct_type = 22,
    event = 23,
    operator = 24,
    type_parameter = 25,

    pub fn fromInt(v: i64) CompletionKind {
        return switch (v) {
            1 => .text,
            2 => .method,
            3 => .function,
            4 => .constructor,
            5 => .field,
            6 => .variable,
            7 => .class,
            8 => .interface,
            9 => .module,
            10 => .property,
            11 => .unit,
            12 => .value,
            13 => .enum_type,
            14 => .keyword,
            15 => .snippet,
            16 => .color,
            17 => .file,
            18 => .reference,
            19 => .folder,
            20 => .enum_member,
            21 => .constant,
            22 => .struct_type,
            23 => .event,
            24 => .operator,
            25 => .type_parameter,
            else => .other,
        };
    }

    pub fn name(self: CompletionKind) []const u8 {
        return switch (self) {
            .text, .other => "Text",
            .method => "Method",
            .function => "Function",
            .constructor => "Constructor",
            .field => "Field",
            .variable => "Variable",
            .class => "Class",
            .interface => "Interface",
            .module => "Module",
            .property => "Property",
            .unit => "Unit",
            .value => "Value",
            .enum_type => "Enum",
            .keyword => "Keyword",
            .snippet => "Snippet",
            .color => "Color",
            .file => "File",
            .reference => "Reference",
            .folder => "Folder",
            .enum_member => "Enum Member",
            .constant => "Constant",
            .struct_type => "Struct",
            .event => "Event",
            .operator => "Operator",
            .type_parameter => "Type Parameter",
        };
    }

    pub fn badge(self: CompletionKind) []const u8 {
        return switch (self) {
            .method, .function => "M",
            .constructor => "N",
            .field, .property => "F",
            .variable => "V",
            .class, .struct_type => "C",
            .interface => "I",
            .module => "P",
            .keyword, .operator => "K",
            .snippet => "S",
            .enum_type, .enum_member => "E",
            .constant, .value => "c",
            .type_parameter => "T",
            .unit, .color, .file, .reference, .folder, .event, .text, .other => "·",
        };
    }
};

pub const TriggerKind = enum(u8) {
    invoked = 1,
    trigger_character = 2,
    incomplete = 3,
};

pub const CompletionItem = struct {
    label_buf: [96]u8 = undefined,
    label_len: usize = 0,
    filter_buf: [96]u8 = undefined,
    filter_len: usize = 0,
    insert_buf: [160]u8 = undefined,
    insert_len: usize = 0,
    detail_buf: [96]u8 = undefined,
    detail_len: usize = 0,
    sort_buf: [32]u8 = undefined,
    sort_len: usize = 0,
    doc_buf: [384]u8 = undefined,
    doc_len: usize = 0,
    name_buf: [96]u8 = undefined,
    name_len: usize = 0,
    meta_buf: [64]u8 = undefined,
    meta_len: usize = 0,
    kind: CompletionKind = .other,
    has_edit_range: bool = false,
    edit_range: Range = .{},
    is_internal: bool = false,

    pub fn label(self: *const CompletionItem) []const u8 {
        return self.label_buf[0..self.label_len];
    }

    pub fn filterText(self: *const CompletionItem) []const u8 {
        return if (self.filter_len > 0) self.filter_buf[0..self.filter_len] else self.displayName();
    }

    pub fn insertText(self: *const CompletionItem) []const u8 {
        return if (self.insert_len > 0) self.insert_buf[0..self.insert_len] else self.label();
    }

    pub fn detail(self: *const CompletionItem) []const u8 {
        return self.detail_buf[0..self.detail_len];
    }

    pub fn sortText(self: *const CompletionItem) []const u8 {
        return if (self.sort_len > 0) self.sort_buf[0..self.sort_len] else self.filterText();
    }

    pub fn displayName(self: *const CompletionItem) []const u8 {
        return if (self.name_len > 0) self.name_buf[0..self.name_len] else self.label();
    }

    pub fn displayMeta(self: *const CompletionItem) []const u8 {
        return self.meta_buf[0..self.meta_len];
    }

    pub fn doc(self: *const CompletionItem) []const u8 {
        return self.doc_buf[0..self.doc_len];
    }

    pub fn docLine(self: *const CompletionItem) []const u8 {
        const full = self.doc();
        return if (std.mem.indexOfScalar(u8, full, '\n')) |nl| full[0..nl] else full;
    }

    pub fn isInternalPackage(self: *const CompletionItem) bool {
        return self.is_internal;
    }
};

pub const CompletionList = struct {
    items: [max_completion_items]CompletionItem = undefined,
    count: usize = 0,
    is_incomplete: bool = false,
    truncated: bool = false,

    pub fn slice(self: *const CompletionList) []const CompletionItem {
        return self.items[0..self.count];
    }
};

pub const Location = struct {
    uri_buf: [512]u8 = undefined,
    uri_len: usize = 0,
    range: Range = .{},

    pub fn uri(self: *const Location) []const u8 {
        return self.uri_buf[0..self.uri_len];
    }
};

pub const LocationList = struct {
    items: [max_locations]Location = undefined,
    count: usize = 0,

    pub fn slice(self: *const LocationList) []const Location {
        return self.items[0..self.count];
    }
};

pub const TextEdit = struct {
    range: Range = .{},
    new_text: []u8 = &.{},
};

pub const FileEdit = struct {
    uri: []u8,
    edits: []TextEdit,
};

pub const WorkspaceEdit = struct {
    files: []FileEdit = &.{},

    pub fn deinit(self: *WorkspaceEdit, a: std.mem.Allocator) void {
        for (self.files) |f| {
            a.free(f.uri);
            freeTextEdits(a, f.edits);
        }
        if (self.files.len > 0) a.free(self.files);
        self.files = &.{};
    }
};

pub const CodeActionItem = struct {
    title: []u8,
    kind: []u8,
    edit: WorkspaceEdit,

    pub fn deinit(self: *CodeActionItem, a: std.mem.Allocator) void {
        a.free(self.title);
        a.free(self.kind);
        self.edit.deinit(a);
    }
};

pub fn freeTextEdits(a: std.mem.Allocator, edits: []TextEdit) void {
    for (edits) |e| if (e.new_text.len > 0) a.free(e.new_text);
    if (edits.len > 0) a.free(edits);
}

pub fn freeCodeActions(a: std.mem.Allocator, actions: []CodeActionItem) void {
    for (actions) |*act| act.deinit(a);
    if (actions.len > 0) a.free(actions);
}

// =============================================================================
// Request encoders
// =============================================================================

pub fn encodeHover(a: std.mem.Allocator, id: u64, uri: []const u8, pos: Position) ![]u8 {
    return encodePosRequest(a, id, "textDocument/hover", uri, pos);
}

pub fn encodeCompletion(a: std.mem.Allocator, id: u64, uri: []const u8, pos: Position) ![]u8 {
    return encodePosRequest(a, id, "textDocument/completion", uri, pos);
}

pub fn encodeCompletionContext(
    a: std.mem.Allocator,
    id: u64,
    uri: []const u8,
    pos: Position,
    trigger_kind: TriggerKind,
    trigger_char: ?u8,
) ![]u8 {
    var ch_buf: [1]u8 = undefined;
    const payload = if (trigger_kind == .trigger_character and trigger_char != null) blk: {
        ch_buf[0] = trigger_char.?;
        break :blk try std.json.Stringify.valueAlloc(a, .{
            .jsonrpc = "2.0",
            .id = id,
            .method = "textDocument/completion",
            .params = .{
                .textDocument = .{ .uri = uri },
                .position = .{ .line = pos.line, .character = pos.character },
                .context = .{
                    .triggerKind = @intFromEnum(trigger_kind),
                    .triggerCharacter = ch_buf[0..1],
                },
            },
        }, .{});
    } else try std.json.Stringify.valueAlloc(a, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "textDocument/completion",
        .params = .{
            .textDocument = .{ .uri = uri },
            .position = .{ .line = pos.line, .character = pos.character },
            .context = .{
                .triggerKind = @intFromEnum(trigger_kind),
            },
        },
    }, .{});
    defer a.free(payload);
    return protocol.encodeFrame(a, payload);
}

pub fn encodeDefinition(a: std.mem.Allocator, id: u64, uri: []const u8, pos: Position) ![]u8 {
    return encodePosRequest(a, id, "textDocument/definition", uri, pos);
}

pub fn encodeReferences(a: std.mem.Allocator, id: u64, uri: []const u8, pos: Position, include_declaration: bool) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(a, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "textDocument/references",
        .params = .{
            .textDocument = .{ .uri = uri },
            .position = .{ .line = pos.line, .character = pos.character },
            .context = .{ .includeDeclaration = include_declaration },
        },
    }, .{});
    defer a.free(payload);
    return protocol.encodeFrame(a, payload);
}

pub fn encodeFormatting(a: std.mem.Allocator, id: u64, uri: []const u8, tab_size: u32, insert_spaces: bool) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(a, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "textDocument/formatting",
        .params = .{
            .textDocument = .{ .uri = uri },
            .options = .{ .tabSize = tab_size, .insertSpaces = insert_spaces },
        },
    }, .{});
    defer a.free(payload);
    return protocol.encodeFrame(a, payload);
}

pub fn encodeRename(a: std.mem.Allocator, id: u64, uri: []const u8, pos: Position, new_name: []const u8) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(a, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "textDocument/rename",
        .params = .{
            .textDocument = .{ .uri = uri },
            .position = .{ .line = pos.line, .character = pos.character },
            .newName = new_name,
        },
    }, .{});
    defer a.free(payload);
    return protocol.encodeFrame(a, payload);
}

pub fn encodeCodeAction(a: std.mem.Allocator, id: u64, uri: []const u8, range: Range, diag: ?*const protocol.Diagnostic) ![]u8 {
    const WirePos = struct { line: u32, character: u32 };
    const WireRange = struct { start: WirePos, end: WirePos };
    const WireDiag = struct {
        range: WireRange,
        severity: u8,
        code: []const u8,
        source: []const u8,
        message: []const u8,
    };
    var one: [1]WireDiag = undefined;
    const diags_slice: []const WireDiag = if (diag) |d| blk: {
        one[0] = .{
            .range = .{
                .start = .{ .line = d.line, .character = d.character },
                .end = .{ .line = d.end_line, .character = d.end_character },
            },
            .severity = @intFromEnum(d.severity),
            .code = d.code(),
            .source = d.source(),
            .message = d.message(),
        };
        break :blk one[0..1];
    } else &.{};

    const payload = try std.json.Stringify.valueAlloc(a, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = "textDocument/codeAction",
        .params = .{
            .textDocument = .{ .uri = uri },
            .range = .{
                .start = .{ .line = range.start.line, .character = range.start.character },
                .end = .{ .line = range.end.line, .character = range.end.character },
            },
            .context = .{ .diagnostics = diags_slice },
        },
    }, .{});
    defer a.free(payload);
    return protocol.encodeFrame(a, payload);
}

fn encodePosRequest(a: std.mem.Allocator, id: u64, method: []const u8, uri: []const u8, pos: Position) ![]u8 {
    const payload = try std.json.Stringify.valueAlloc(a, .{
        .jsonrpc = "2.0",
        .id = id,
        .method = method,
        .params = .{
            .textDocument = .{ .uri = uri },
            .position = .{ .line = pos.line, .character = pos.character },
        },
    }, .{});
    defer a.free(payload);
    return protocol.encodeFrame(a, payload);
}

// =============================================================================
// Response parsers
// =============================================================================

pub fn parseHoverResult(a: std.mem.Allocator, json_bytes: []const u8) !?HoverInfo {
    var out = HoverInfo{};
    return if (try parseHoverInto(a, json_bytes, &out)) out else null;
}

/// Parses hover JSON-RPC response directly into `out` (avoids large stack return).
pub noinline fn parseHoverInto(a: std.mem.Allocator, json_bytes: []const u8, out: *HoverInfo) !bool {
    out.text_len = 0;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    defer parsed.deinit();
    const res = getResultObject(parsed.value) orelse return false;
    const contents = res.get("contents") orelse return false;

    appendHoverContents(out, contents);
    while (out.text_len > 0 and (out.text_buf[out.text_len - 1] == '\n' or out.text_buf[out.text_len - 1] == ' ' or out.text_buf[out.text_len - 1] == '\r')) {
        out.text_len -= 1;
    }
    return out.text_len > 0;
}

fn appendHoverContents(out: *HoverInfo, val: std.json.Value) void {
    switch (val) {
        .string => |s| appendCleanMarkdown(out, s),
        .object => |o| if (o.get("value")) |v| if (v == .string) appendCleanMarkdown(out, v.string),
        .array => |arr| {
            for (arr.items) |item| {
                const prev = out.text_len;
                if (prev > 0 and out.text_len + 2 < out.text_buf.len) {
                    out.text_buf[out.text_len] = '\n';
                    out.text_buf[out.text_len + 1] = '\n';
                    out.text_len += 2;
                }
                appendHoverContents(out, item);
                if (out.text_len == prev + 2) out.text_len = prev;
            }
        },
        else => {},
    }
}

/// Strips markdown code-fence lines (```java / ```), raw `[text](url)` link URLs,
/// and inline emphasis markers so hover cards read like crisp prose.
fn appendCleanMarkdown(out: *HoverInfo, raw: []const u8) void {
    var lines = std.mem.splitScalar(u8, raw, '\n');
    var first = true;
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const trimmed = std.mem.trim(u8, line, " \t");
        if (std.mem.startsWith(u8, trimmed, "```")) continue;
        if (!first and out.text_len < out.text_buf.len) {
            out.text_buf[out.text_len] = '\n';
            out.text_len += 1;
        }
        first = false;
        var i: usize = 0;
        while (i < line.len and out.text_len < out.text_buf.len) {
            // Convert markdown link `[label](url)` -> `label`.
            if (line[i] == '[') {
                if (std.mem.indexOfScalarPos(u8, line, i + 1, ']')) |close_b| {
                    if (close_b + 1 < line.len and line[close_b + 1] == '(') {
                        if (std.mem.indexOfScalarPos(u8, line, close_b + 2, ')')) |close_p| {
                            const lbl = line[i + 1 .. close_b];
                            const copy_len = @min(lbl.len, out.text_buf.len - out.text_len);
                            @memcpy(out.text_buf[out.text_len .. out.text_len + copy_len], lbl[0..copy_len]);
                            out.text_len += copy_len;
                            i = close_p + 1;
                            continue;
                        }
                    }
                }
            }
            if (line[i] == '*') {
                i += 1;
                continue;
            }
            out.text_buf[out.text_len] = line[i];
            out.text_len += 1;
            i += 1;
        }
        if (out.text_len >= out.text_buf.len) break;
    }
}

pub fn parseCompletionResult(a: std.mem.Allocator, json_bytes: []const u8) !CompletionList {
    var out = CompletionList{};
    try parseCompletionInto(a, json_bytes, &out);
    return out;
}

/// Parses completion JSON-RPC response directly into `out` (zero large stack copies).
/// Scans the full list so high-priority keywords/symbols are kept even when servers
/// emit hundreds of internal JDK classes first.
pub noinline fn parseCompletionInto(a: std.mem.Allocator, json_bytes: []const u8, out: *CompletionList) !void {
    return parseCompletionFilteredInto(a, json_bytes, "", out);
}

/// Parses completion JSON-RPC response directly into `out`, prioritizing items
/// matching `prefix` when the server returns more items than `max_completion_items`.
pub noinline fn parseCompletionFilteredInto(
    a: std.mem.Allocator,
    json_bytes: []const u8,
    prefix: []const u8,
    out: *CompletionList,
) !void {
    out.count = 0;
    out.is_incomplete = false;
    out.truncated = false;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    defer parsed.deinit();
    const result = getResultValue(parsed.value) orelse return;
    const arr = switch (result) {
        .array => |list| list.items,
        .object => |o| blk: {
            if (o.get("isIncomplete")) |inc| if (inc == .bool) {
                out.is_incomplete = inc.bool;
            };
            break :blk if (o.get("items")) |iv| (if (iv == .array) iv.array.items else return) else return;
        },
        else => return,
    };

    const has_prefix = prefix.len > 0;
    // Pass order:
    //  0: prefix-matching non-internal (when prefix is non-empty)
    //  1: subsequence-matching non-internal (when prefix is non-empty)
    //  2: remaining non-internal (when prefix is empty)
    //  3: internal items (only when prefix is empty or matches)
    const Pass = enum { prefix_public, fuzzy_public, all_public, matching_internal };
    const passes: []const Pass = if (has_prefix)
        &.{ .prefix_public, .fuzzy_public, .matching_internal }
    else
        &.{ .all_public, .matching_internal };

    for (passes) |pass| {
        for (arr) |item_val| {
            if (out.count >= max_completion_items) {
                out.truncated = true;
                return;
            }
            if (item_val != .object) continue;
            const o = item_val.object;
            const label_val = o.get("label") orelse continue;
            if (label_val != .string or label_val.string.len == 0) continue;

            const raw_detail: []const u8 = blk: {
                if (o.get("detail")) |dv| if (dv == .string and dv.string.len > 0) break :blk dv.string;
                if (o.get("labelDetails")) |ld| if (ld == .object) {
                    if (ld.object.get("detail")) |dv| if (dv == .string and dv.string.len > 0) break :blk dv.string;
                    if (ld.object.get("description")) |dv| if (dv == .string and dv.string.len > 0) break :blk dv.string;
                };
                break :blk "";
            };
            const internal = looksInternal(label_val.string, raw_detail);
            const raw_filter: []const u8 = if (o.get("filterText")) |fv|
                (if (fv == .string and fv.string.len > 0) fv.string else label_val.string)
            else
                label_val.string;

            const keep = switch (pass) {
                .prefix_public => !internal and startsWithIgnoreCase(raw_filter, prefix),
                .fuzzy_public => !internal and !startsWithIgnoreCase(raw_filter, prefix) and isSubsequenceIgnoreCase(raw_filter, prefix),
                .all_public => !internal,
                .matching_internal => internal and (!has_prefix or isSubsequenceIgnoreCase(raw_filter, prefix)),
            };
            if (!keep) continue;

            var item = &out.items[out.count];
            item.* = .{ .is_internal = internal };
            item.label_len = @min(label_val.string.len, item.label_buf.len);
            @memcpy(item.label_buf[0..item.label_len], label_val.string[0..item.label_len]);

            if (o.get("kind")) |kv| if (kv == .integer) {
                item.kind = CompletionKind.fromInt(kv.integer);
            };
            if (o.get("filterText")) |fv| if (fv == .string and fv.string.len > 0) {
                copySingleLine(&item.filter_buf, &item.filter_len, fv.string);
            };
            if (o.get("sortText")) |sv| if (sv == .string and sv.string.len > 0) {
                copySingleLine(&item.sort_buf, &item.sort_len, sv.string);
            };
            if (raw_detail.len > 0) {
                copySingleLine(&item.detail_buf, &item.detail_len, raw_detail);
            }
            if (o.get("documentation")) |docv| {
                switch (docv) {
                    .string => |ds| copyCleanDoc(&item.doc_buf, &item.doc_len, ds),
                    .object => |do| if (do.get("value")) |vv| if (vv == .string) {
                        copyCleanDoc(&item.doc_buf, &item.doc_len, vv.string);
                    },
                    else => {},
                }
            }

            var insert_src: []const u8 = label_val.string;
            if (o.get("textEdit")) |tev| if (tev == .object) {
                if (tev.object.get("newText")) |nt| if (nt == .string) {
                    insert_src = nt.string;
                };
                if (tev.object.get("range")) |rv| if (parseRange(rv)) |r| {
                    item.has_edit_range = true;
                    item.edit_range = r;
                };
            };
            if (!item.has_edit_range) {
                if (o.get("insertText")) |itv| if (itv == .string and itv.string.len > 0) {
                    insert_src = itv.string;
                };
            }
            stripSnippetInto(&item.insert_buf, &item.insert_len, insert_src);
            populateDisplayFields(item);
            out.count += 1;
        }
    }
}

fn startsWithIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    return std.ascii.eqlIgnoreCase(haystack[0..needle.len], needle);
}

fn isSubsequenceIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    var i: usize = 0;
    for (needle) |q| {
        const ql = std.ascii.toLower(q);
        while (i < haystack.len and std.ascii.toLower(haystack[i]) != ql) i += 1;
        if (i == haystack.len) return false;
        i += 1;
    }
    return true;
}

fn copyCleanDoc(buf: []u8, len_out: *usize, raw: []const u8) void {
    var out: usize = 0;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    var first = true;
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const trimmed = std.mem.trim(u8, line, " \t");
        if (std.mem.startsWith(u8, trimmed, "```")) continue;
        if (trimmed.len == 0 and first) continue;
        if (!first and out < buf.len) {
            buf[out] = '\n';
            out += 1;
        }
        first = false;
        var i: usize = 0;
        while (i < line.len and out < buf.len) {
            if (line[i] == '[') {
                if (std.mem.indexOfScalarPos(u8, line, i + 1, ']')) |close_b| {
                    if (close_b + 1 < line.len and line[close_b + 1] == '(') {
                        if (std.mem.indexOfScalarPos(u8, line, close_b + 2, ')')) |close_p| {
                            const lbl = line[i + 1 .. close_b];
                            const copy_len = @min(lbl.len, buf.len - out);
                            @memcpy(buf[out .. out + copy_len], lbl[0..copy_len]);
                            out += copy_len;
                            i = close_p + 1;
                            continue;
                        }
                    }
                }
            }
            if (line[i] == '*' or line[i] == '`') {
                i += 1;
                continue;
            }
            buf[out] = line[i];
            out += 1;
            i += 1;
        }
        if (out >= buf.len) break;
    }
    while (out > 0 and (buf[out - 1] == '\n' or buf[out - 1] == ' ' or buf[out - 1] == '\r')) out -= 1;
    len_out.* = out;
}

fn looksInternal(lbl: []const u8, det: []const u8) bool {
    const markers = [_][]const u8{
        ".internal",
        "jdk.internal",
        "com.sun.",
        "sun.",
        "org.jcp.",
        "javax.swing.plaf.",
    };
    for (markers) |m| {
        if (std.mem.indexOf(u8, det, m) != null or std.mem.indexOf(u8, lbl, m) != null) return true;
    }
    return false;
}

/// Splits JDTLS / clangd / LSP labels into crisp non-redundant `(displayName, displayMeta)`.
fn populateDisplayFields(item: *CompletionItem) void {
    const lbl = std.mem.trimStart(u8, item.label(), " ");
    const det = item.detail();

    // JDTLS method/field format: `greet(String name) : String`
    if (std.mem.lastIndexOf(u8, lbl, " : ")) |sep| {
        const left = std.mem.trim(u8, lbl[0..sep], " \t");
        const right = std.mem.trim(u8, lbl[sep + 3 ..], " \t");
        copySingleLine(&item.name_buf, &item.name_len, left);
        copySingleLine(&item.meta_buf, &item.meta_len, right);
        return;
    }
    // JDTLS class/type format: `StackOverflowError - java.lang`
    if (std.mem.lastIndexOf(u8, lbl, " - ")) |sep| {
        const left = std.mem.trim(u8, lbl[0..sep], " \t");
        const right = std.mem.trim(u8, lbl[sep + 3 ..], " \t");
        copySingleLine(&item.name_buf, &item.name_len, left);
        copySingleLine(&item.meta_buf, &item.meta_len, right);
        return;
    }
    copySingleLine(&item.name_buf, &item.name_len, lbl);
    if (det.len > 0 and !std.mem.eql(u8, det, lbl)) {
        // Avoid repeating `java.lang.String` when label is already `String`: show just package if prefixed.
        if (std.mem.endsWith(u8, det, lbl) and det.len > lbl.len + 1 and det[det.len - lbl.len - 1] == '.') {
            copySingleLine(&item.meta_buf, &item.meta_len, det[0 .. det.len - lbl.len - 1]);
        } else {
            copySingleLine(&item.meta_buf, &item.meta_len, det);
        }
    }
}

pub fn parseLocationsResult(a: std.mem.Allocator, json_bytes: []const u8) !LocationList {
    var out = LocationList{};
    try parseLocationsInto(a, json_bytes, &out);
    return out;
}

/// Parses definition/references locations directly into `out` (zero large stack copies).
pub noinline fn parseLocationsInto(a: std.mem.Allocator, json_bytes: []const u8, out: *LocationList) !void {
    out.count = 0;
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    defer parsed.deinit();
    const result = getResultValue(parsed.value) orelse return;
    switch (result) {
        .object => appendLocation(out, result),
        .array => |arr| for (arr.items) |item| appendLocation(out, item),
        else => {},
    }
}

fn appendLocation(out: *LocationList, val: std.json.Value) void {
    if (out.count >= max_locations or val != .object) return;
    const o = val.object;
    // Support both Location (`uri` + `range`) and LocationLink (`targetUri` + `targetSelectionRange`/`targetRange`).
    const uri_val = o.get("uri") orelse o.get("targetUri") orelse return;
    if (uri_val != .string or uri_val.string.len == 0) return;
    const range_val = o.get("range") orelse o.get("targetSelectionRange") orelse o.get("targetRange") orelse return;
    const range = parseRange(range_val) orelse return;

    var loc = &out.items[out.count];
    loc.* = .{ .range = range };
    loc.uri_len = @min(uri_val.string.len, loc.uri_buf.len);
    @memcpy(loc.uri_buf[0..loc.uri_len], uri_val.string[0..loc.uri_len]);
    out.count += 1;
}

pub fn parseTextEditsResult(a: std.mem.Allocator, json_bytes: []const u8) ![]TextEdit {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    defer parsed.deinit();
    const result = getResultValue(parsed.value) orelse return &.{};
    if (result != .array) return &.{};
    return parseTextEditArray(a, result.array.items);
}

pub fn parseWorkspaceEditResult(a: std.mem.Allocator, json_bytes: []const u8) !?WorkspaceEdit {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    defer parsed.deinit();
    const result = getResultValue(parsed.value) orelse return null;
    if (result != .object) return null;
    const we = try parseWorkspaceEditValue(a, result);
    if (we.files.len == 0) return null;
    return we;
}

pub fn parseCodeActionsResult(a: std.mem.Allocator, json_bytes: []const u8) ![]CodeActionItem {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    defer parsed.deinit();
    const result = getResultValue(parsed.value) orelse return &.{};
    if (result != .array) return &.{};

    var list: std.ArrayList(CodeActionItem) = .empty;
    errdefer {
        for (list.items) |*item| item.deinit(a);
        list.deinit(a);
    }

    for (result.array.items) |entry| {
        if (entry != .object) continue;
        const o = entry.object;
        const title_val = o.get("title") orelse continue;
        if (title_val != .string or title_val.string.len == 0) continue;
        const edit_val: std.json.Value = blk: {
            if (o.get("edit")) |ev| if (ev == .object) break :blk ev;
            // Support JDTLS / LSP commands carrying an embedded WorkspaceEdit argument.
            if (o.get("command")) |cv| if (cv == .object) {
                if (cv.object.get("arguments")) |args| if (args == .array and args.array.items.len > 0) {
                    if (args.array.items[0] == .object) break :blk args.array.items[0];
                };
            };
            continue;
        };
        var we = try parseWorkspaceEditValue(a, edit_val);
        if (we.files.len == 0) {
            we.deinit(a);
            continue;
        }
        errdefer we.deinit(a);
        const title = try a.dupe(u8, title_val.string);
        errdefer a.free(title);
        const kind_str: []const u8 = if (o.get("kind")) |kv| (if (kv == .string) kv.string else "") else "";
        const kind = try a.dupe(u8, kind_str);
        try list.append(a, .{ .title = title, .kind = kind, .edit = we });
    }
    return list.toOwnedSlice(a);
}

fn parseWorkspaceEditValue(a: std.mem.Allocator, val: std.json.Value) !WorkspaceEdit {
    if (val != .object) return .{};
    const o = val.object;
    var files: std.ArrayList(FileEdit) = .empty;
    errdefer {
        for (files.items) |f| {
            a.free(f.uri);
            freeTextEdits(a, f.edits);
        }
        files.deinit(a);
    }

    if (o.get("documentChanges")) |dc| if (dc == .array) {
        for (dc.array.items) |item| {
            if (item != .object) continue;
            const td = item.object.get("textDocument") orelse continue;
            if (td != .object) continue;
            const uri_val = td.object.get("uri") orelse continue;
            if (uri_val != .string) continue;
            const edits_val = item.object.get("edits") orelse continue;
            if (edits_val != .array) continue;
            const edits = try parseTextEditArray(a, edits_val.array.items);
            if (edits.len == 0) continue;
            errdefer freeTextEdits(a, edits);
            try files.append(a, .{ .uri = try a.dupe(u8, uri_val.string), .edits = edits });
        }
    };

    if (files.items.len == 0) {
        if (o.get("changes")) |ch| if (ch == .object) {
            var it = ch.object.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.* != .array) continue;
                const edits = try parseTextEditArray(a, kv.value_ptr.array.items);
                if (edits.len == 0) continue;
                errdefer freeTextEdits(a, edits);
                try files.append(a, .{ .uri = try a.dupe(u8, kv.key_ptr.*), .edits = edits });
            }
        };
    }

    return .{ .files = try files.toOwnedSlice(a) };
}

fn parseTextEditArray(a: std.mem.Allocator, items: []const std.json.Value) ![]TextEdit {
    var list: std.ArrayList(TextEdit) = .empty;
    errdefer {
        for (list.items) |e| if (e.new_text.len > 0) a.free(e.new_text);
        list.deinit(a);
    }
    for (items) |ev| {
        if (ev != .object) continue;
        const rv = ev.object.get("range") orelse continue;
        const range = parseRange(rv) orelse continue;
        const ntv = ev.object.get("newText") orelse continue;
        if (ntv != .string) continue;
        const text: []u8 = if (ntv.string.len > 0) try a.dupe(u8, ntv.string) else &.{};
        try list.append(a, .{ .range = range, .new_text = text });
    }
    return list.toOwnedSlice(a);
}

// =============================================================================
// TextEdit application
// =============================================================================

/// Applies LSP `TextEdit`s to `original` in reverse document order and returns a newly allocated string.
pub fn applyTextEdits(a: std.mem.Allocator, original: []const u8, edits: []const TextEdit) ![]u8 {
    if (edits.len == 0) return a.dupe(u8, original);

    const ByteEdit = struct {
        start: usize,
        end: usize,
        new_text: []const u8,
        order: usize,
    };

    var resolved = try a.alloc(ByteEdit, edits.len);
    defer a.free(resolved);
    for (edits, 0..) |e, idx| {
        const s = protocol.positionToByteOffset(original, e.range.start);
        const end = @max(s, protocol.positionToByteOffset(original, e.range.end));
        resolved[idx] = .{ .start = s, .end = end, .new_text = e.new_text, .order = idx };
    }

    std.mem.sort(ByteEdit, resolved, {}, struct {
        fn lessThan(_: void, lhs: ByteEdit, rhs: ByteEdit) bool {
            if (lhs.start != rhs.start) return lhs.start > rhs.start;
            if (lhs.end != rhs.end) return lhs.end > rhs.end;
            return lhs.order > rhs.order;
        }
    }.lessThan);

    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(a);
    try buf.appendSlice(a, original);

    for (resolved) |e| {
        if (e.start > buf.items.len or e.end > buf.items.len or e.start > e.end) continue;
        try buf.replaceRange(a, e.start, e.end - e.start, e.new_text);
    }
    return buf.toOwnedSlice(a);
}

// =============================================================================
// Internal helpers
// =============================================================================

fn getResultValue(root_val: std.json.Value) ?std.json.Value {
    const root = switch (root_val) {
        .object => |o| o,
        else => return null,
    };
    return root.get("result");
}

fn getResultObject(root_val: std.json.Value) ?std.json.ObjectMap {
    const res = getResultValue(root_val) orelse return null;
    return switch (res) {
        .object => |o| o,
        else => null,
    };
}

fn parseRange(val: std.json.Value) ?Range {
    if (val != .object) return null;
    const sv = val.object.get("start") orelse return null;
    const ev = val.object.get("end") orelse return null;
    return .{
        .start = parsePosition(sv) orelse return null,
        .end = parsePosition(ev) orelse return null,
    };
}

fn parsePosition(val: std.json.Value) ?Position {
    if (val != .object) return null;
    const lv = val.object.get("line") orelse return null;
    const cv = val.object.get("character") orelse return null;
    if (lv != .integer or cv != .integer or lv.integer < 0 or cv.integer < 0) return null;
    return .{ .line = @intCast(lv.integer), .character = @intCast(cv.integer) };
}

fn copySingleLine(buf: []u8, len_out: *usize, raw: []const u8) void {
    var out: usize = 0;
    for (raw) |ch| {
        if (out >= buf.len) break;
        if (ch == '\r' or ch == '\n') break;
        buf[out] = ch;
        out += 1;
    }
    len_out.* = out;
}

/// Removes simple LSP snippet markers (`$0`, `$1`, `${1:name}` -> `name`).
fn stripSnippetInto(buf: []u8, len_out: *usize, raw: []const u8) void {
    var out: usize = 0;
    var i: usize = 0;
    while (i < raw.len and out < buf.len) {
        if (raw[i] == '$' and i + 1 < raw.len) {
            if (std.ascii.isDigit(raw[i + 1])) {
                i += 2;
                while (i < raw.len and std.ascii.isDigit(raw[i])) i += 1;
                continue;
            }
            if (raw[i + 1] == '{') {
                if (std.mem.indexOfScalarPos(u8, raw, i + 2, '}')) |close| {
                    const inner = raw[i + 2 .. close];
                    if (std.mem.indexOfScalar(u8, inner, ':')) |colon| {
                        const placeholder = inner[colon + 1 ..];
                        const copy_len = @min(placeholder.len, buf.len - out);
                        @memcpy(buf[out .. out + copy_len], placeholder[0..copy_len]);
                        out += copy_len;
                    }
                    i = close + 1;
                    continue;
                }
            }
        }
        buf[out] = raw[i];
        out += 1;
        i += 1;
    }
    len_out.* = out;
}

test "UTF-8 <-> LSP UTF-16 position conversion and applyTextEdits" {
    const a = std.testing.allocator;
    const text = "int a = 1;\nString s = \"😀hi\";\nreturn a;";
    const hi_idx = std.mem.indexOf(u8, text, "hi").?;
    const pos = protocol.byteOffsetToPosition(text, hi_idx);
    try std.testing.expectEqual(@as(u32, 1), pos.line);
    // `String s = "` (12) + 😀 (2 UTF-16 code units) = 14
    try std.testing.expectEqual(@as(u32, 14), pos.character);
    try std.testing.expectEqual(hi_idx, protocol.positionToByteOffset(text, pos));

    const edits = [_]TextEdit{
        .{ .range = .{ .start = .{ .line = 0, .character = 4 }, .end = .{ .line = 0, .character = 5 } }, .new_text = @constCast("count") },
        .{ .range = .{ .start = .{ .line = 2, .character = 7 }, .end = .{ .line = 2, .character = 8 } }, .new_text = @constCast("count") },
    };
    const updated = try applyTextEdits(a, text, &edits);
    defer a.free(updated);
    try std.testing.expectEqualStrings("int count = 1;\nString s = \"😀hi\";\nreturn count;", updated);
}

test "hover, completion, location, code action, and workspace edit parsers" {
    const a = std.testing.allocator;

    // Hover with markdown code fences
    const hover_json = "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"contents\":{\"kind\":\"markdown\",\"value\":\"```java\\nvoid println(String x)\\n```\\nPrints a String.\"}}}";
    const h = (try parseHoverResult(a, hover_json)).?;
    try std.testing.expectEqualStrings("void println(String x)\nPrints a String.", h.text());

    // CompletionList with snippet stripping + textEdit
    const comp_json = "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"isIncomplete\":false,\"items\":[{\"label\":\"println\",\"kind\":2,\"detail\":\"void\",\"insertText\":\"println(${1:x})\"}]}}";
    const cl = try parseCompletionResult(a, comp_json);
    try std.testing.expectEqual(@as(usize, 1), cl.count);
    try std.testing.expectEqualStrings("println", cl.items[0].label());
    try std.testing.expectEqualStrings("println(x)", cl.items[0].insertText());
    try std.testing.expectEqualStrings("M", cl.items[0].kind.badge());

    // Definition LocationLink
    const def_json = "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":[{\"targetUri\":\"file:///tmp/A.java\",\"targetSelectionRange\":{\"start\":{\"line\":5,\"character\":2},\"end\":{\"line\":5,\"character\":8}}}]}";
    const locs = try parseLocationsResult(a, def_json);
    try std.testing.expectEqual(@as(usize, 1), locs.count);
    try std.testing.expectEqualStrings("file:///tmp/A.java", locs.items[0].uri());
    try std.testing.expectEqual(@as(u32, 5), locs.items[0].range.start.line);

    // Rename WorkspaceEdit with documentChanges (JDTLS format)
    const ren_json = "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{\"documentChanges\":[{\"textDocument\":{\"uri\":\"file:///tmp/A.java\",\"version\":1},\"edits\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":0,\"character\":3}},\"newText\":\"bar\"}]}]}}";
    var we = (try parseWorkspaceEditResult(a, ren_json)).?;
    defer we.deinit(a);
    try std.testing.expectEqual(@as(usize, 1), we.files.len);
    try std.testing.expectEqualStrings("bar", we.files[0].edits[0].new_text);

    // CodeAction with inline edit
    const ca_json = "{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":[{\"title\":\"Change type to String\",\"kind\":\"quickfix\",\"edit\":{\"changes\":{\"file:///tmp/A.java\":[{\"range\":{\"start\":{\"line\":3,\"character\":8},\"end\":{\"line\":3,\"character\":11}},\"newText\":\"String\"}]}}},{\"title\":\"Import List\",\"kind\":\"quickfix\",\"command\":{\"command\":\"java.apply.workspaceEdit\",\"arguments\":[{\"changes\":{\"file:///tmp/A.java\":[{\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":0,\"character\":0}},\"newText\":\"import java.util.List;\\n\"}]}}]}}]}";
    const actions = try parseCodeActionsResult(a, ca_json);
    defer freeCodeActions(a, actions);
    try std.testing.expectEqual(@as(usize, 2), actions.len);
    try std.testing.expectEqualStrings("Change type to String", actions[0].title);
    try std.testing.expectEqualStrings("Import List", actions[1].title);
    try std.testing.expectEqualStrings("import java.util.List;\n", actions[1].edit.files[0].edits[0].new_text);
}
