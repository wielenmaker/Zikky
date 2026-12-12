//! LSP status, language-to-server registry, per-file diagnostics, and transport
//! lifecycle hooks wired into `AppState`.
//!
//! Never spawns or blocks the UI thread on its own: without a plugged-in
//! `Transport`, `State` tracks the active file's language, matched server
//! descriptor, and diagnostics cleanly in `.off` state.

const std = @import("std");
pub const protocol = @import("protocol.zig");

pub const Capabilities = protocol.Capabilities;
pub const Diagnostic = protocol.Diagnostic;
pub const DiagnosticsSummary = protocol.DiagnosticsSummary;
pub const Severity = protocol.Severity;

pub const ServerStatus = enum {
    off,
    starting,
    ready,
    err,

    pub fn label(self: ServerStatus) []const u8 {
        return switch (self) {
            .off => "Off",
            .starting => "Starting",
            .ready => "Ready",
            .err => "Error",
        };
    }
};

/// Descriptor for a language server binary and its baseline capabilities.
pub const ServerSpec = struct {
    name: []const u8,
    command: []const []const u8,
    default_capabilities: Capabilities = .{},
};

/// A recognized file language, its LSP `languageId`, display name, and optional server.
pub const Language = struct {
    id: []const u8,
    display: []const u8,
    server: ?ServerSpec = null,
    exts: []const []const u8 = &.{},
    names: []const []const u8 = &.{},
};

const zls_spec = ServerSpec{
    .name = "zls",
    .command = &.{"zls"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true, .rename = true },
};

const rust_analyzer_spec = ServerSpec{
    .name = "rust-analyzer",
    .command = &.{"rust-analyzer"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true, .rename = true, .code_action = true },
};

const ts_server_spec = ServerSpec{
    .name = "typescript-language-server",
    .command = &.{ "typescript-language-server", "--stdio" },
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true, .rename = true, .code_action = true },
};

const pyright_spec = ServerSpec{
    .name = "pyright",
    .command = &.{ "pyright-langserver", "--stdio" },
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .diagnostics = true, .rename = true },
};

const gopls_spec = ServerSpec{
    .name = "gopls",
    .command = &.{"gopls"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true, .rename = true, .code_action = true },
};

const clangd_spec = ServerSpec{
    .name = "clangd",
    .command = &.{"clangd"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true, .rename = true },
};

const sourcekit_spec = ServerSpec{
    .name = "sourcekit-lsp",
    .command = &.{"sourcekit-lsp"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .diagnostics = true },
};

const lua_ls_spec = ServerSpec{
    .name = "lua-language-server",
    .command = &.{"lua-language-server"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true },
};

const jdtls_spec = ServerSpec{
    .name = "jdtls",
    .command = &.{"jdtls"},
    .default_capabilities = .{ .text_document_sync = .incremental, .hover = true, .completion = true, .definition = true, .references = true, .formatting = true, .diagnostics = true, .rename = true, .code_action = true },
};

/// Registered language server shown in Settings › LSP.
pub const ServerEntry = struct {
    name: []const u8,
    languages: []const u8,
};

/// All unique language servers Zikky can auto-start, in display order.
pub const servers = [_]ServerEntry{
    .{ .name = zls_spec.name, .languages = "Zig" },
    .{ .name = rust_analyzer_spec.name, .languages = "Rust" },
    .{ .name = ts_server_spec.name, .languages = "TypeScript / JavaScript" },
    .{ .name = pyright_spec.name, .languages = "Python" },
    .{ .name = gopls_spec.name, .languages = "Go" },
    .{ .name = clangd_spec.name, .languages = "C / C++" },
    .{ .name = sourcekit_spec.name, .languages = "Swift" },
    .{ .name = jdtls_spec.name, .languages = "Java" },
    .{ .name = lua_ls_spec.name, .languages = "Lua" },
};

pub const plain_text = Language{
    .id = "plaintext",
    .display = "Plain Text",
    .exts = &.{ "txt", "rst" },
};

/// Language registry: exact basenames first, then case-insensitive extensions.
pub const languages = [_]Language{
    .{ .id = "zig", .display = "Zig", .server = zls_spec, .exts = &.{ "zig", "zon" } },
    .{ .id = "rust", .display = "Rust", .server = rust_analyzer_spec, .exts = &.{"rs"} },
    .{ .id = "typescript", .display = "TypeScript", .server = ts_server_spec, .exts = &.{ "ts", "mts", "cts" } },
    .{ .id = "typescriptreact", .display = "TSX", .server = ts_server_spec, .exts = &.{"tsx"} },
    .{ .id = "javascript", .display = "JavaScript", .server = ts_server_spec, .exts = &.{ "js", "mjs", "cjs" } },
    .{ .id = "javascriptreact", .display = "JSX", .server = ts_server_spec, .exts = &.{"jsx"} },
    .{ .id = "python", .display = "Python", .server = pyright_spec, .exts = &.{ "py", "pyi", "pyw" } },
    .{ .id = "go", .display = "Go", .server = gopls_spec, .exts = &.{"go"}, .names = &.{ "go.mod", "go.work" } },
    .{ .id = "c", .display = "C", .server = clangd_spec, .exts = &.{ "c", "h" } },
    .{ .id = "cpp", .display = "C++", .server = clangd_spec, .exts = &.{ "cc", "cpp", "cxx", "hh", "hpp", "hxx" } },
    .{ .id = "swift", .display = "Swift", .server = sourcekit_spec, .exts = &.{"swift"} },
    .{ .id = "java", .display = "Java", .server = jdtls_spec, .exts = &.{"java"} },
    .{ .id = "lua", .display = "Lua", .server = lua_ls_spec, .exts = &.{"lua"} },
    .{ .id = "json", .display = "JSON", .exts = &.{ "json", "jsonc", "json5" } },
    .{ .id = "yaml", .display = "YAML", .exts = &.{ "yaml", "yml" } },
    .{ .id = "toml", .display = "TOML", .exts = &.{"toml"} },
    .{ .id = "markdown", .display = "Markdown", .exts = &.{ "md", "markdown", "mdx" }, .names = &.{ "README", "CHANGELOG" } },
    .{ .id = "html", .display = "HTML", .exts = &.{ "html", "htm", "xhtml" } },
    .{ .id = "css", .display = "CSS", .exts = &.{ "css", "scss", "sass", "less" } },
    .{ .id = "shellscript", .display = "Shell", .exts = &.{ "sh", "bash", "zsh", "fish" }, .names = &.{ ".bashrc", ".zshrc", ".profile" } },
    .{ .id = "sql", .display = "SQL", .exts = &.{"sql"} },
    .{ .id = "dockerfile", .display = "Dockerfile", .exts = &.{"dockerfile"}, .names = &.{ "Dockerfile", "Containerfile" } },
    .{ .id = "makefile", .display = "Makefile", .exts = &.{"mk"}, .names = &.{ "Makefile", "makefile", "GNUmakefile" } },
    .{ .id = "diff", .display = "Diff", .exts = &.{ "diff", "patch" } },
};

/// Resolves a file name (or path) to its `Language`; unknown files fall back to `plain_text`.
pub fn languageForFile(name_or_path: []const u8) Language {
    const base = std.fs.path.basename(name_or_path);
    for (languages) |lang| {
        for (lang.names) |exact| if (std.mem.eql(u8, exact, base)) return lang;
    }
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return plain_text;
    const ext = base[dot + 1 ..];
    for (languages) |lang| {
        for (lang.exts) |e| if (std.ascii.eqlIgnoreCase(e, ext)) return lang;
    }
    return plain_text;
}

/// Returns the registered server descriptor for an LSP `languageId`, if any.
pub fn serverForLanguage(language_id: []const u8) ?ServerSpec {
    for (languages) |lang| {
        if (std.mem.eql(u8, lang.id, language_id)) return lang.server;
    }
    return null;
}

/// Plug-in transport interface for spawning and talking to an LSP server (stdio or mock).
pub const Transport = struct {
    ctx: *anyopaque,
    start: *const fn (ctx: *anyopaque, spec: ServerSpec, root: []const u8) anyerror!void,
    send: *const fn (ctx: *anyopaque, framed_message: []const u8) anyerror!void,
    stop: *const fn (ctx: *anyopaque) void,
};

/// Compact snapshot read by the footer bar.
pub const StatusView = struct {
    status: ServerStatus,
    server_name: []const u8,
    language_id: []const u8,
    language_display: []const u8,
    diagnostics: DiagnosticsSummary,
    has_file: bool,
};

pub const max_diagnostic_files = 64;

const FileEntry = struct {
    key_buf: [std.fs.max_path_bytes]u8 = undefined,
    key_len: usize = 0,
    summary: DiagnosticsSummary = .{},
    items: [protocol.max_file_diagnostics]Diagnostic = undefined,
    item_count: usize = 0,

    fn key(self: *const FileEntry) []const u8 {
        return self.key_buf[0..self.key_len];
    }
};

/// LSP session state owned by `AppState`.
pub const LspState = struct {
    status: ServerStatus = .off,
    server_name: []const u8 = "",
    language_id: []const u8 = "",
    language_display: []const u8 = "",
    active_name_buf: [256]u8 = undefined,
    active_name_len: usize = 0,
    raw_active_path_buf: [std.fs.max_path_bytes]u8 = undefined,
    raw_active_path_len: usize = 0,
    active_path_buf: [std.fs.max_path_bytes]u8 = undefined,
    active_path_len: usize = 0,
    has_file: bool = false,
    capabilities: Capabilities = .{},
    last_error: []const u8 = "",
    next_request_id: u64 = 1,
    transport: ?Transport = null,
    files: [max_diagnostic_files]FileEntry = undefined,
    file_count: usize = 0,

    pub fn activeName(self: *const LspState) []const u8 {
        return self.active_name_buf[0..self.active_name_len];
    }

    pub fn activePath(self: *const LspState) []const u8 {
        return self.active_path_buf[0..self.active_path_len];
    }

    fn rawActivePath(self: *const LspState) []const u8 {
        return self.raw_active_path_buf[0..self.raw_active_path_len];
    }

    /// Keeps language, matched server descriptor, and active path in sync with the shown tab.
    /// Fast no-op when the active file has not changed; never spawns or blocks.
    pub fn syncActiveFile(self: *LspState, name: ?[]const u8, path: ?[]const u8) void {
        const n = name orelse "";
        const p = path orelse "";
        const has = name != null;
        if (self.has_file == has and std.mem.eql(u8, self.activeName(), n) and std.mem.eql(u8, self.rawActivePath(), p)) {
            return;
        }
        self.has_file = has;
        self.active_name_len = @min(n.len, self.active_name_buf.len);
        @memcpy(self.active_name_buf[0..self.active_name_len], n[0..self.active_name_len]);
        self.raw_active_path_len = @min(p.len, self.raw_active_path_buf.len);
        @memcpy(self.raw_active_path_buf[0..self.raw_active_path_len], p[0..self.raw_active_path_len]);
        // Canonicalize once on tab change so symlinks (/tmp -> /private/tmp) and relative paths
        // always match server file:// URIs with zero syscalls during render frames.
        const canon = normalizePath(&self.active_path_buf, p);
        self.active_path_len = canon.len;
        if (!has) {
            self.language_id = "";
            self.language_display = "";
            if (self.status == .off or self.status == .err) {
                self.server_name = "";
                self.status = .off;
                self.last_error = "";
            }
            return;
        }
        const lang = languageForFile(n);
        self.language_id = lang.id;
        self.language_display = lang.display;
        if (self.status == .off or self.status == .err) {
            const next_server = if (lang.server) |spec| spec.name else "";
            if (!std.mem.eql(u8, self.server_name, next_server)) {
                self.server_name = next_server;
                self.status = .off;
                self.last_error = "";
            }
        }
    }

    pub fn attachTransport(self: *LspState, transport: Transport) void {
        self.transport = transport;
    }

    /// Starts the language server for the active language via the attached `Transport`
    /// and sends the framed `initialize` request. Safe when no transport or server exists.
    pub fn startServer(self: *LspState, allocator: std.mem.Allocator, root: []const u8) void {
        const spec = serverForLanguage(self.language_id) orelse {
            self.status = .off;
            self.server_name = "";
            return;
        };
        self.server_name = spec.name;
        const tr = self.transport orelse {
            self.status = .off;
            return;
        };
        tr.start(tr.ctx, spec, root) catch |err| {
            self.markError(@errorName(err));
            return;
        };
        self.status = .starting;
        self.last_error = "";
        self.capabilities = .{};

        var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
        const root_uri = if (root.len > 0) protocol.fileUri(&uri_buf, root) else null;
        const id = self.next_request_id;
        self.next_request_id += 1;
        const msg = protocol.encodeInitialize(allocator, id, root_uri) catch |err| {
            self.markError(@errorName(err));
            return;
        };
        defer allocator.free(msg);
        tr.send(tr.ctx, msg) catch |err| {
            self.markError(@errorName(err));
            return;
        };
    }

    pub fn markReady(self: *LspState, capabilities: Capabilities) void {
        self.status = .ready;
        self.capabilities = capabilities;
        self.last_error = "";
    }

    pub fn markError(self: *LspState, message: []const u8) void {
        self.status = .err;
        self.last_error = message;
    }

    /// Stops any active server transport and returns cleanly to `.off`.
    pub fn stop(self: *LspState) void {
        if (self.transport) |tr| {
            if (self.status == .starting or self.status == .ready) tr.stop(tr.ctx);
        }
        self.status = .off;
        self.capabilities = .{};
        self.last_error = "";
        self.refreshServerName();
    }

    /// Keeps `server_name` aligned with the active file's language when no server is running.
    pub fn refreshServerName(self: *LspState) void {
        if (self.status != .off and self.status != .err) return;
        if (!self.has_file) {
            self.server_name = "";
            return;
        }
        self.server_name = if (serverForLanguage(self.language_id)) |spec| spec.name else "";
    }

    /// Sends `textDocument/didOpen` if the server is ready and a transport is attached.
    pub fn didOpen(self: *LspState, allocator: std.mem.Allocator, path: []const u8, language_id: []const u8, version: i32, text: []const u8) void {
        if (self.status != .ready) return;
        const tr = self.transport orelse return;
        var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
        const uri = protocol.fileUri(&uri_buf, path) orelse return;
        const msg = protocol.encodeDidOpen(allocator, uri, language_id, version, text) catch return;
        defer allocator.free(msg);
        tr.send(tr.ctx, msg) catch |err| self.markError(@errorName(err));
    }

    /// Sends `textDocument/didChange` if the server is ready and a transport is attached.
    pub fn didChange(self: *LspState, allocator: std.mem.Allocator, path: []const u8, version: i32, text: []const u8) void {
        if (self.status != .ready) return;
        const tr = self.transport orelse return;
        var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
        const uri = protocol.fileUri(&uri_buf, path) orelse return;
        const msg = protocol.encodeDidChange(allocator, uri, version, text) catch return;
        defer allocator.free(msg);
        tr.send(tr.ctx, msg) catch |err| self.markError(@errorName(err));
    }

    /// Sends `textDocument/didClose` if the server is ready and a transport is attached.
    pub fn didClose(self: *LspState, allocator: std.mem.Allocator, path: []const u8) void {
        if (self.status != .ready) return;
        const tr = self.transport orelse return;
        var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
        const uri = protocol.fileUri(&uri_buf, path) orelse return;
        const msg = protocol.encodeDidClose(allocator, uri) catch return;
        defer allocator.free(msg);
        tr.send(tr.ctx, msg) catch |err| self.markError(@errorName(err));
    }

    /// Sends `textDocument/didSave` if the server is ready and a transport is attached.
    pub fn didSave(self: *LspState, allocator: std.mem.Allocator, path: []const u8, text: ?[]const u8) void {
        if (self.status != .ready) return;
        const tr = self.transport orelse return;
        var uri_buf: [std.fs.max_path_bytes + 16]u8 = undefined;
        const uri = protocol.fileUri(&uri_buf, path) orelse return;
        const msg = protocol.encodeDidSave(allocator, uri, text) catch return;
        defer allocator.free(msg);
        tr.send(tr.ctx, msg) catch |err| self.markError(@errorName(err));
    }

    /// Handles an incoming LSP JSON-RPC payload (without Content-Length framing).
    pub fn handleMessage(self: *LspState, allocator: std.mem.Allocator, json_payload: []const u8) void {
        if (protocol.parsePublishDiagnostics(allocator, json_payload) catch null) |pub_diag| {
            self.setFileDiagnostics(pub_diag.uri(), pub_diag.summary, pub_diag.diagnostics());
            return;
        }
        if (protocol.parseServerRequest(allocator, json_payload) catch null) |req| {
            // Reply to server-to-client requests (e.g. `client/registerCapability`,
            // `window/workDoneProgress/create`, `workspace/configuration`) so servers
            // like JDTLS never stall waiting on client acknowledgements.
            if (self.transport) |tr| {
                const result_json: []const u8 = if (std.mem.eql(u8, req.method(), "workspace/configuration")) "[]" else "null";
                if (protocol.encodeResponse(allocator, req.rawId(), result_json)) |resp| {
                    defer allocator.free(resp);
                    tr.send(tr.ctx, resp) catch {};
                } else |_| {}
            }
            return;
        }
        if (protocol.parseLanguageStatus(allocator, json_payload) catch null) |st| {
            if (std.mem.eql(u8, st.kind(), "Error")) {
                self.markError("Server error");
            }
            return;
        }
        if (protocol.parseInitializeCapabilities(allocator, json_payload) catch null) |caps| {
            self.markReady(caps);
            if (self.transport) |tr| {
                if (protocol.encodeInitialized(allocator)) |msg| {
                    defer allocator.free(msg);
                    tr.send(tr.ctx, msg) catch {};
                } else |_| {}
            }
        }
    }

    /// Records (or clears, if empty) diagnostics for `path_or_uri`.
    pub fn setDiagnostics(self: *LspState, path_or_uri: []const u8, summary: DiagnosticsSummary) void {
        self.setFileDiagnostics(path_or_uri, summary, &.{});
    }

    /// Records diagnostics summary and bounded per-item details for `path_or_uri`.
    pub fn setFileDiagnostics(self: *LspState, path_or_uri: []const u8, summary: DiagnosticsSummary, items: []const Diagnostic) void {
        var norm_buf: [std.fs.max_path_bytes]u8 = undefined;
        const norm = normalizePath(&norm_buf, path_or_uri);
        if (norm.len == 0) return;

        for (self.files[0..self.file_count], 0..) |*entry, i| {
            if (std.mem.eql(u8, entry.key(), norm)) {
                if (summary.total() == 0) {
                    self.removeFileAt(i);
                } else {
                    entry.summary = summary;
                    entry.item_count = @min(items.len, protocol.max_file_diagnostics);
                    @memcpy(entry.items[0..entry.item_count], items[0..entry.item_count]);
                }
                return;
            }
        }
        if (summary.total() == 0 or self.file_count >= max_diagnostic_files) return;
        var entry = &self.files[self.file_count];
        entry.key_len = norm.len;
        @memcpy(entry.key_buf[0..norm.len], norm);
        entry.summary = summary;
        entry.item_count = @min(items.len, protocol.max_file_diagnostics);
        @memcpy(entry.items[0..entry.item_count], items[0..entry.item_count]);
        self.file_count += 1;
    }

    pub fn clearAllDiagnostics(self: *LspState) void {
        self.file_count = 0;
    }

    /// Returns the most severe diagnostic on `line_0based` for the active file, if any.
    pub fn activeDiagnosticAtLine(self: *const LspState, line_0based: u32) ?*const Diagnostic {
        const p = self.activePath();
        if (p.len == 0) return null;
        for (self.files[0..self.file_count]) |*entry| {
            if (std.mem.eql(u8, entry.key(), p)) {
                var best: ?*const Diagnostic = null;
                for (entry.items[0..entry.item_count]) |*d| {
                    if (d.line != line_0based) continue;
                    if (best == null or @intFromEnum(d.severity) < @intFromEnum(best.?.severity)) {
                        best = d;
                    }
                }
                return best;
            }
        }
        return null;
    }

    pub fn clearDiagnostics(self: *LspState, path_or_uri: []const u8) void {
        self.setDiagnostics(path_or_uri, .{});
    }

    pub fn diagnosticsFor(self: *const LspState, path_or_uri: []const u8) DiagnosticsSummary {
        var norm_buf: [std.fs.max_path_bytes]u8 = undefined;
        const norm = normalizePath(&norm_buf, path_or_uri);
        if (norm.len == 0) return .{};
        for (self.files[0..self.file_count]) |*entry| {
            if (std.mem.eql(u8, entry.key(), norm)) return entry.summary;
        }
        return .{};
    }

    pub fn activeDiagnostics(self: *const LspState) DiagnosticsSummary {
        const p = self.activePath();
        if (p.len == 0) return .{};
        for (self.files[0..self.file_count]) |*entry| {
            if (std.mem.eql(u8, entry.key(), p)) return entry.summary;
        }
        return .{};
    }

    /// Returns the stored diagnostic items for the active file (empty if none).
    pub fn activeDiagnosticsList(self: *const LspState) []const Diagnostic {
        const p = self.activePath();
        if (p.len == 0) return &.{};
        for (self.files[0..self.file_count]) |*entry| {
            if (std.mem.eql(u8, entry.key(), p)) {
                return entry.items[0..entry.item_count];
            }
        }
        return &.{};
    }

    /// Allocates the next JSON-RPC request ID and sends a raw framed request via the attached transport.
    pub fn nextRequestId(self: *LspState) u64 {
        const id = self.next_request_id;
        self.next_request_id += 1;
        return id;
    }

    pub fn sendRaw(self: *LspState, framed_message: []const u8) bool {
        if (self.status != .ready) return false;
        const tr = self.transport orelse return false;
        tr.send(tr.ctx, framed_message) catch |err| {
            self.markError(@errorName(err));
            return false;
        };
        return true;
    }

    pub fn workspaceDiagnostics(self: *const LspState) DiagnosticsSummary {
        var total = DiagnosticsSummary{};
        for (self.files[0..self.file_count]) |*entry| total.merge(entry.summary);
        return total;
    }

    pub fn statusView(self: *const LspState) StatusView {
        return .{
            .status = self.status,
            .server_name = self.server_name,
            .language_id = self.language_id,
            .language_display = self.language_display,
            .diagnostics = self.activeDiagnostics(),
            .has_file = self.has_file,
        };
    }

    fn removeFileAt(self: *LspState, index: usize) void {
        if (index >= self.file_count) return;
        if (index + 1 < self.file_count) {
            std.mem.copyForwards(FileEntry, self.files[index .. self.file_count - 1], self.files[index + 1 .. self.file_count]);
        }
        self.file_count -= 1;
    }
};

/// Alias matching Zikky's module naming (`lsp.State` and `lsp.LspState`).
pub const State = LspState;

extern "c" fn realpath(path: [*:0]const u8, resolved_path: [*]u8) ?[*:0]u8;

/// Strips `file://`, decodes `%XX` escapes, and canonicalizes existing symlinks/relative
/// paths (e.g. `/tmp/...` -> `/private/tmp/...` on macOS) so editor paths and server URIs
/// always match identically.
pub fn normalizePath(buf: []u8, path_or_uri: []const u8) []const u8 {
    if (path_or_uri.len == 0 or buf.len == 0) return "";
    const raw = if (std.mem.startsWith(u8, path_or_uri, "file://")) path_or_uri["file://".len..] else path_or_uri;
    var decoded_buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    var out_len: usize = 0;
    var i: usize = 0;
    while (i < raw.len and out_len < std.fs.max_path_bytes) {
        if (raw[i] == '%' and i + 2 < raw.len) {
            if (hexByte(raw[i + 1], raw[i + 2])) |decoded| {
                decoded_buf[out_len] = decoded;
                out_len += 1;
                i += 3;
                continue;
            }
        }
        decoded_buf[out_len] = raw[i];
        out_len += 1;
        i += 1;
    }
    decoded_buf[out_len] = 0;
    var resolved: [std.fs.max_path_bytes]u8 = undefined;
    if (realpath(@ptrCast(&decoded_buf), &resolved)) |ptr| {
        const span = std.mem.span(ptr);
        const n = @min(span.len, buf.len);
        @memcpy(buf[0..n], span[0..n]);
        return buf[0..n];
    }
    const n = @min(out_len, buf.len);
    @memcpy(buf[0..n], decoded_buf[0..n]);
    return buf[0..n];
}

fn hexByte(hi: u8, lo: u8) ?u8 {
    const a = hexDigit(hi) orelse return null;
    const b = hexDigit(lo) orelse return null;
    return (a << 4) | b;
}

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

test "language and server registry lookup" {
    const zig_lang = languageForFile("src/main.zig");
    try std.testing.expectEqualStrings("zig", zig_lang.id);
    try std.testing.expectEqualStrings("Zig", zig_lang.display);
    try std.testing.expectEqualStrings("zls", zig_lang.server.?.name);

    const ts_lang = languageForFile("app.TSX");
    try std.testing.expectEqualStrings("typescriptreact", ts_lang.id);
    try std.testing.expectEqualStrings("TSX", ts_lang.display);
    try std.testing.expectEqualStrings("typescript-language-server", ts_lang.server.?.name);

    const rs_lang = languageForFile("lib.rs");
    try std.testing.expectEqualStrings("rust-analyzer", rs_lang.server.?.name);

    const py_lang = languageForFile("script.py");
    try std.testing.expectEqualStrings("pyright", py_lang.server.?.name);

    const go_lang = languageForFile("main.go");
    try std.testing.expectEqualStrings("gopls", go_lang.server.?.name);

    const java_lang = languageForFile("Main.java");
    try std.testing.expectEqualStrings("java", java_lang.id);
    try std.testing.expectEqualStrings("Java", java_lang.display);
    try std.testing.expectEqualStrings("jdtls", java_lang.server.?.name);

    const md_lang = languageForFile("README.md");
    try std.testing.expectEqualStrings("Markdown", md_lang.display);
    try std.testing.expectEqual(@as(?ServerSpec, null), md_lang.server);

    const unknown = languageForFile("Untitled");
    try std.testing.expectEqualStrings("plaintext", unknown.id);
    try std.testing.expectEqualStrings("Plain Text", unknown.display);
    try std.testing.expectEqual(@as(?ServerSpec, null), serverForLanguage("plaintext"));
}

test "diagnostics per-file normalization and workspace aggregation" {
    var st = LspState{};
    st.syncActiveFile("main.zig", "/Users/dev/my app/main.zig");
    try std.testing.expectEqualStrings("zls", st.server_name);
    try std.testing.expectEqual(ServerStatus.off, st.status);

    // Diagnostics arriving as percent-encoded file:// URI match the active raw path.
    st.setDiagnostics("file:///Users/dev/my%20app/main.zig", .{ .errors = 2, .warnings = 3 });
    st.setDiagnostics("/Users/dev/my app/other.zig", .{ .errors = 1, .warnings = 0 });

    const active = st.activeDiagnostics();
    try std.testing.expectEqual(@as(u32, 2), active.errors);
    try std.testing.expectEqual(@as(u32, 3), active.warnings);

    const ws = st.workspaceDiagnostics();
    try std.testing.expectEqual(@as(u32, 3), ws.errors);
    try std.testing.expectEqual(@as(u32, 3), ws.warnings);

    // Clearing active file diagnostics removes only that entry.
    st.clearDiagnostics("/Users/dev/my app/main.zig");
    try std.testing.expectEqual(@as(u32, 0), st.activeDiagnostics().total());
    try std.testing.expectEqual(@as(u32, 1), st.workspaceDiagnostics().errors);
}

test "transport lifecycle: start, initialize, diagnostics, error, stop" {
    const Mock = struct {
        fail_start: bool = false,
        started: usize = 0,
        stopped: usize = 0,
        sent_count: usize = 0,
        last_sent: [1024]u8 = undefined,
        last_len: usize = 0,

        fn start(ctx: *anyopaque, _: ServerSpec, _: []const u8) anyerror!void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (self.fail_start) return error.FileNotFound;
            self.started += 1;
        }
        fn send(ctx: *anyopaque, msg: []const u8) anyerror!void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.sent_count += 1;
            self.last_len = @min(msg.len, self.last_sent.len);
            @memcpy(self.last_sent[0..self.last_len], msg[0..self.last_len]);
        }
        fn stop(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.stopped += 1;
        }
        fn transport(self: *@This()) Transport {
            return .{ .ctx = self, .start = start, .send = send, .stop = stop };
        }
    };

    const a = std.testing.allocator;
    var mock = Mock{};
    var st = LspState{};
    st.attachTransport(mock.transport());
    st.syncActiveFile("main.zig", "/tmp/proj/main.zig");

    // 1. Start server -> .starting and sends initialize.
    st.startServer(a, "/tmp/proj");
    try std.testing.expectEqual(ServerStatus.starting, st.status);
    try std.testing.expectEqual(@as(usize, 1), mock.started);
    try std.testing.expectEqual(@as(usize, 1), mock.sent_count);
    try std.testing.expect(std.mem.indexOf(u8, mock.last_sent[0..mock.last_len], "\"initialize\"") != null);

    // 2. Receive InitializeResult -> .ready + capabilities + initialized notification sent.
    st.handleMessage(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"capabilities\":{\"hoverProvider\":true,\"definitionProvider\":true,\"textDocumentSync\":1}}}");
    try std.testing.expectEqual(ServerStatus.ready, st.status);
    try std.testing.expect(st.capabilities.hover);
    try std.testing.expect(st.capabilities.definition);
    try std.testing.expectEqual(protocol.SyncKind.full, st.capabilities.text_document_sync);
    try std.testing.expectEqual(@as(usize, 2), mock.sent_count);

    // 3. didOpen sends framed notification; publishDiagnostics updates active file counts.
    st.didOpen(a, "/tmp/proj/main.zig", "zig", 1, "const x = 1;");
    try std.testing.expectEqual(@as(usize, 3), mock.sent_count);
    try std.testing.expect(std.mem.indexOf(u8, mock.last_sent[0..mock.last_len], "textDocument/didOpen") != null);

    st.handleMessage(a, "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"file:///tmp/proj/main.zig\",\"diagnostics\":[{\"severity\":1},{\"severity\":2},{\"severity\":2}]}}");
    const view = st.statusView();
    try std.testing.expectEqual(ServerStatus.ready, view.status);
    try std.testing.expectEqual(@as(u32, 1), view.diagnostics.errors);
    try std.testing.expectEqual(@as(u32, 2), view.diagnostics.warnings);

    // 4. Stop -> .off cleanly.
    st.stop();
    try std.testing.expectEqual(ServerStatus.off, st.status);
    try std.testing.expectEqual(@as(usize, 1), mock.stopped);

    // 5. Missing binary / start error -> .err safely without blocking.
    mock.fail_start = true;
    st.startServer(a, "/tmp/proj");
    try std.testing.expectEqual(ServerStatus.err, st.status);
    try std.testing.expectEqualStrings("FileNotFound", st.last_error);

    // 6. Switching to a different language clears the previous server's error state.
    st.syncActiveFile("lib.rs", "/tmp/proj/lib.rs");
    try std.testing.expectEqual(ServerStatus.off, st.status);
    try std.testing.expectEqualStrings("rust-analyzer", st.server_name);
    try std.testing.expectEqualStrings("", st.last_error);

    // 7. Server-to-client requests (like JDTLS registerCapability) receive JSON-RPC replies.
    mock.fail_start = false;
    st.syncActiveFile("Main.java", "/tmp/proj/Main.java");
    st.startServer(a, "/tmp/proj");
    const before_reply = mock.sent_count;
    st.handleMessage(a, "{\"jsonrpc\":\"2.0\",\"id\":\"cap-1\",\"method\":\"client/registerCapability\",\"params\":{}}");
    try std.testing.expectEqual(before_reply + 1, mock.sent_count);
    try std.testing.expect(std.mem.indexOf(u8, mock.last_sent[0..mock.last_len], "\"id\":\"cap-1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, mock.last_sent[0..mock.last_len], "\"result\":null") != null);

    // 8. Per-line diagnostic lookup returns the highest-severity diagnostic on that line.
    st.handleMessage(a, "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"file:///tmp/proj/Main.java\",\"diagnostics\":[{\"range\":{\"start\":{\"line\":3,\"character\":4}},\"severity\":2,\"message\":\"unused variable\"},{\"range\":{\"start\":{\"line\":3,\"character\":10}},\"severity\":1,\"message\":\"cannot find symbol\"}]}}");
    const line_diag = st.activeDiagnosticAtLine(3).?;
    try std.testing.expectEqual(Severity.err, line_diag.severity);
    try std.testing.expectEqualStrings("cannot find symbol", line_diag.message());
    try std.testing.expectEqual(@as(?*const Diagnostic, null), st.activeDiagnosticAtLine(0));
}

test "servers registry covers every language server without duplicates" {
    for (servers, 0..) |entry, i| {
        for (servers[i + 1 ..]) |other| {
            try std.testing.expect(!std.mem.eql(u8, entry.name, other.name));
        }
    }
    for (languages) |lang| {
        const spec = lang.server orelse continue;
        var found = false;
        for (servers) |entry| {
            if (std.mem.eql(u8, entry.name, spec.name)) {
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}
