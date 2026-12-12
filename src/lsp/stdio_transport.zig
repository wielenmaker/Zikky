//! Real stdio LSP transport: spawns a language server child process over POSIX
//! stdin/stdout pipes, frames JSON-RPC messages on a background reader thread,
//! and queues incoming payloads for the UI thread without ever blocking rendering.

const std = @import("std");
const lsp = @import("lsp.zig");
const protocol = @import("protocol.zig");
const features = @import("features.zig");

const c = std.c;

extern "c" fn close(fd: c_int) c_int;
extern "c" fn dup2(oldfd: c_int, newfd: c_int) c_int;
extern "c" fn fork() c.pid_t;
extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
extern "c" fn open(path: [*:0]const u8, oflag: c_int, ...) c_int;
extern "c" fn usleep(usec: u32) c_int;

const X_OK: c_int = 1;
const O_WRONLY: c_int = 1;
const WNOHANG: c_int = 1;

pub const StdioTransport = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    pid: c.pid_t = -1,
    stdin_fd: c_int = -1,
    stdout_fd: c_int = -1,
    wake: [2]c_int = .{ -1, -1 },
    thread: ?std.Thread = null,
    write_mutex: std.Io.Mutex = .init,
    queue_mutex: std.Io.Mutex = .init,
    queue: std.ArrayList([]u8) = .empty,
    exited: std.atomic.Value(bool) = .init(false),
    on_event: ?*const fn () void = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, on_event: ?*const fn () void) StdioTransport {
        return .{
            .gpa = gpa,
            .io = io,
            .on_event = on_event,
        };
    }

    pub fn transport(self: *StdioTransport) lsp.Transport {
        return .{
            .ctx = self,
            .start = startImpl,
            .send = sendImpl,
            .stop = stopImpl,
        };
    }

    pub fn isRunning(self: *const StdioTransport) bool {
        return self.pid > 0 and !self.exited.load(.acquire);
    }

    /// Moves all queued incoming JSON-RPC payloads to the caller (which must free each item and the slice).
    pub fn drainMessages(self: *StdioTransport, out_allocator: std.mem.Allocator) [][]u8 {
        self.queue_mutex.lockUncancelable(self.io);
        defer self.queue_mutex.unlock(self.io);
        if (self.queue.items.len == 0) return &.{};
        const out = out_allocator.alloc([]u8, self.queue.items.len) catch return &.{};
        @memcpy(out, self.queue.items);
        self.queue.clearRetainingCapacity();
        return out;
    }

    /// Releases a batch previously returned by `drainMessages`.
    pub fn freeMessages(self: *StdioTransport, out_allocator: std.mem.Allocator, msgs: [][]u8) void {
        for (msgs) |m| self.gpa.free(m);
        if (msgs.len > 0) out_allocator.free(msgs);
    }

    /// True if `cmd` resolves to an executable file on PATH or standard macOS tool directories.
    pub fn commandExists(cmd: []const u8) bool {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        return resolveCommand(&buf, cmd) != null;
    }

    /// Resolves `cmd` against PATH and macOS user/Homebrew bin directories so bundled
    /// `.app` launches (where Finder strips PATH) still find installed language servers.
    pub fn resolveCommand(buf: []u8, cmd: []const u8) ?[:0]const u8 {
        if (cmd.len == 0) return null;
        if (std.mem.indexOfScalar(u8, cmd, '/') != null) {
            const path = std.fmt.bufPrintSentinel(buf, "{s}", .{cmd}, 0) catch return null;
            return if (access(path.ptr, X_OK) == 0) path else null;
        }
        if (c.getenv("PATH")) |raw_path| {
            var it = std.mem.splitScalar(u8, std.mem.span(raw_path), ':');
            while (it.next()) |dir| {
                if (dir.len == 0) continue;
                if (tryJoinExecutable(buf, dir, cmd)) |found| return found;
            }
        }
        if (c.getenv("HOME")) |raw_home| {
            const home = std.mem.span(raw_home);
            const home_suffixes = [_][]const u8{ "/.local/bin", "/.cargo/bin", "/bin" };
            for (home_suffixes) |suffix| {
                var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
                const dir = std.fmt.bufPrint(&dir_buf, "{s}{s}", .{ home, suffix }) catch continue;
                if (tryJoinExecutable(buf, dir, cmd)) |found| return found;
            }
        }
        const fallbacks = [_][]const u8{ "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin" };
        for (fallbacks) |dir| {
            if (tryJoinExecutable(buf, dir, cmd)) |found| return found;
        }
        return null;
    }

    fn tryJoinExecutable(buf: []u8, dir: []const u8, cmd: []const u8) ?[:0]const u8 {
        const trimmed = std.mem.trimEnd(u8, dir, "/");
        const path = std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ trimmed, cmd }, 0) catch return null;
        return if (access(path.ptr, X_OK) == 0) path else null;
    }

    fn startImpl(ctx: *anyopaque, spec: lsp.ServerSpec, root: []const u8) anyerror!void {
        const self: *StdioTransport = @ptrCast(@alignCast(ctx));
        self.stopInternal();
        if (spec.command.len == 0) return error.InvalidCommand;

        var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
        const exe = resolveCommand(&exe_buf, spec.command[0]) orelse return error.FileNotFound;

        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();

        // Build argv before fork (child may only call async-signal-safe functions).
        var argv: std.ArrayList(?[*:0]const u8) = .empty;
        try argv.append(a, (try a.dupeSentinel(u8, exe, 0)).ptr);
        for (spec.command[1..]) |arg| {
            try argv.append(a, (try a.dupeSentinel(u8, arg, 0)).ptr);
        }

        // Eclipse JDTLS requires a writable per-workspace `-data` directory.
        if (std.mem.eql(u8, spec.name, "jdtls")) {
            const data_dir = try jdtlsDataDir(a, self.io, root);
            try argv.append(a, "-data");
            try argv.append(a, data_dir.ptr);
        }
        try argv.append(a, null);
        const argv_ptr: [*:null]const ?[*:0]const u8 = @ptrCast(argv.items.ptr);

        // Build envp with an augmented PATH so tools like jdtls find python3/java even from Finder.
        const envp = try buildChildEnv(a);
        const cwd_z: ?[:0]const u8 = if (root.len > 0) try a.dupeSentinel(u8, root, 0) else null;

        var stdin_pipe: [2]c_int = .{ -1, -1 };
        var stdout_pipe: [2]c_int = .{ -1, -1 };
        if (c.pipe(&stdin_pipe) != 0) return error.PipeFailed;
        errdefer {
            _ = close(stdin_pipe[0]);
            _ = close(stdin_pipe[1]);
        }
        if (c.pipe(&stdout_pipe) != 0) return error.PipeFailed;
        errdefer {
            _ = close(stdout_pipe[0]);
            _ = close(stdout_pipe[1]);
        }
        if (c.pipe(&self.wake) != 0) return error.PipeFailed;
        errdefer {
            _ = close(self.wake[0]);
            _ = close(self.wake[1]);
            self.wake = .{ -1, -1 };
        }

        const pid = fork();
        if (pid < 0) return error.ForkFailed;
        if (pid == 0) {
            _ = dup2(stdin_pipe[0], 0);
            _ = dup2(stdout_pipe[1], 1);
            const devnull = open("/dev/null", O_WRONLY);
            if (devnull >= 0) {
                _ = dup2(devnull, 2);
                if (devnull > 2) _ = close(devnull);
            }
            _ = close(stdin_pipe[0]);
            _ = close(stdin_pipe[1]);
            _ = close(stdout_pipe[0]);
            _ = close(stdout_pipe[1]);
            _ = close(self.wake[0]);
            _ = close(self.wake[1]);
            if (cwd_z) |dir| _ = c.chdir(dir.ptr);
            _ = c.execve(exe.ptr, argv_ptr, envp);
            c._exit(127);
        }

        _ = close(stdin_pipe[0]);
        _ = close(stdout_pipe[1]);
        self.pid = pid;
        self.stdin_fd = stdin_pipe[1];
        self.stdout_fd = stdout_pipe[0];
        self.exited.store(false, .release);
        self.thread = try std.Thread.spawn(.{}, readLoop, .{self});
    }

    fn sendImpl(ctx: *anyopaque, framed_message: []const u8) anyerror!void {
        const self: *StdioTransport = @ptrCast(@alignCast(ctx));
        if (self.stdin_fd < 0 or self.exited.load(.acquire)) return error.NotConnected;
        self.write_mutex.lockUncancelable(self.io);
        defer self.write_mutex.unlock(self.io);
        if (self.stdin_fd < 0) return error.NotConnected;
        var rest = framed_message;
        while (rest.len > 0) {
            const n = c.write(self.stdin_fd, rest.ptr, rest.len);
            if (n < 0) {
                const err = std.posix.errno(n);
                if (err == .INTR or err == .AGAIN) continue;
                return error.WriteFailed;
            }
            if (n == 0) return error.WriteFailed;
            rest = rest[@intCast(n)..];
        }
    }

    fn stopImpl(ctx: *anyopaque) void {
        const self: *StdioTransport = @ptrCast(@alignCast(ctx));
        self.stopInternal();
    }

    pub fn stopInternal(self: *StdioTransport) void {
        if (self.stdin_fd >= 0) {
            // Politely ask the server to shut down before closing stdin.
            if (protocol.encodeShutdown(self.gpa, 999_999)) |msg| {
                defer self.gpa.free(msg);
                _ = sendImpl(self, msg) catch {};
            } else |_| {}
            if (protocol.encodeExit(self.gpa)) |msg| {
                defer self.gpa.free(msg);
                _ = sendImpl(self, msg) catch {};
            } else |_| {}
            self.write_mutex.lockUncancelable(self.io);
            _ = close(self.stdin_fd);
            self.stdin_fd = -1;
            self.write_mutex.unlock(self.io);
        }

        if (self.wake[1] >= 0) {
            _ = c.write(self.wake[1], "x", 1);
        }
        if (self.thread) |th| {
            th.join();
            self.thread = null;
        }
        if (self.stdout_fd >= 0) {
            _ = close(self.stdout_fd);
            self.stdout_fd = -1;
        }
        if (self.wake[0] >= 0) {
            _ = close(self.wake[0]);
            self.wake[0] = -1;
        }
        if (self.wake[1] >= 0) {
            _ = close(self.wake[1]);
            self.wake[1] = -1;
        }
        if (self.pid > 0) {
            _ = c.kill(self.pid, .TERM);
            var reaped = false;
            var attempts: usize = 0;
            while (attempts < 15) : (attempts += 1) {
                if (c.waitpid(self.pid, null, WNOHANG) != 0) {
                    reaped = true;
                    break;
                }
                _ = usleep(10_000);
            }
            if (!reaped) {
                _ = c.kill(self.pid, .KILL);
                _ = c.waitpid(self.pid, null, 0);
            }
            self.pid = -1;
        }

        self.exited.store(false, .release);
        self.queue_mutex.lockUncancelable(self.io);
        for (self.queue.items) |m| self.gpa.free(m);
        self.queue.clearRetainingCapacity();
        self.queue_mutex.unlock(self.io);
    }

    pub fn deinit(self: *StdioTransport) void {
        self.stopInternal();
        self.queue.deinit(self.gpa);
    }

    fn readLoop(self: *StdioTransport) void {
        var accum: std.ArrayList(u8) = .empty;
        defer accum.deinit(self.gpa);
        var buf: [16 * 1024]u8 = undefined;

        while (true) {
            var fds = [_]c.pollfd{
                .{ .fd = self.stdout_fd, .events = c.POLL.IN, .revents = 0 },
                .{ .fd = self.wake[0], .events = c.POLL.IN, .revents = 0 },
            };
            if (c.poll(&fds, fds.len, -1) < 0) continue;
            if (fds[1].revents != 0) return;

            const n = readBytes(self.stdout_fd, &buf);
            if (n == 0) break;

            accum.appendSlice(self.gpa, buf[0..n]) catch {
                accum.clearRetainingCapacity();
                continue;
            };

            var pushed_any = false;
            while (true) {
                const frame_opt = protocol.nextFrame(accum.items) catch {
                    // Skip past any stray non-LSP output (e.g. JVM startup notice) to next header.
                    if (std.mem.indexOfPos(u8, accum.items, 1, "Content-Length:")) |next_idx| {
                        const rem = accum.items.len - next_idx;
                        std.mem.copyForwards(u8, accum.items[0..rem], accum.items[next_idx..]);
                        accum.items.len = rem;
                        continue;
                    }
                    accum.clearRetainingCapacity();
                    break;
                };
                const frame = frame_opt orelse break;
                if (self.gpa.dupe(u8, frame.body)) |payload| {
                    self.queue_mutex.lockUncancelable(self.io);
                    self.queue.append(self.gpa, payload) catch self.gpa.free(payload);
                    self.queue_mutex.unlock(self.io);
                    pushed_any = true;
                } else |_| {}
                const rem = accum.items.len - frame.consumed;
                if (rem > 0) {
                    std.mem.copyForwards(u8, accum.items[0..rem], accum.items[frame.consumed..]);
                }
                accum.items.len = rem;
            }
            if (pushed_any) {
                if (self.on_event) |cb| cb();
            }
        }

        self.exited.store(true, .release);
        if (self.on_event) |cb| cb();
    }
};

fn readBytes(fd: c_int, buf: []u8) usize {
    while (true) {
        const n = c.read(fd, buf.ptr, buf.len);
        if (n >= 0) return @intCast(n);
        if (std.posix.errno(n) != .INTR) return 0;
    }
}

fn jdtlsDataDir(a: std.mem.Allocator, io: std.Io, root: []const u8) ![:0]const u8 {
    const key = if (root.len > 0) root else "default";
    const hash = std.hash.Fnv1a_64.hash(key);
    const dir = if (c.getenv("HOME")) |raw_home|
        try std.fmt.allocPrintSentinel(a, "{s}/.cache/zikky/jdtls/{x:0>16}", .{ std.mem.span(raw_home), hash }, 0)
    else
        try std.fmt.allocPrintSentinel(a, "/tmp/zikky-jdtls/{x:0>16}", .{hash}, 0);
    std.Io.Dir.createDirPath(.cwd(), io, dir) catch {};
    return dir;
}

fn buildChildEnv(a: std.mem.Allocator) ![*:null]const ?[*:0]const u8 {
    var env: std.ArrayList(?[*:0]const u8) = .empty;
    const existing_path: []const u8 = if (c.getenv("PATH")) |p| std.mem.span(p) else "/usr/bin:/bin:/usr/sbin:/sbin";
    const home_extra = if (c.getenv("HOME")) |raw_home|
        try std.fmt.allocPrint(a, "{s}/.local/bin:{s}/.cargo/bin:", .{ std.mem.span(raw_home), std.mem.span(raw_home) })
    else
        "";
    const path_entry = try std.fmt.allocPrintSentinel(
        a,
        "PATH={s}{s}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
        .{ home_extra, existing_path },
        0,
    );

    var i: usize = 0;
    while (c.environ[i]) |entry| : (i += 1) {
        const e = std.mem.span(entry);
        if (std.mem.startsWith(u8, e, "PATH=")) continue;
        try env.append(a, entry);
    }
    try env.append(a, path_entry.ptr);
    try env.append(a, null);
    return @ptrCast(env.items.ptr);
}

test "resolveCommand locates standard executables and rejects missing ones" {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const sh = StdioTransport.resolveCommand(&buf, "sh");
    try std.testing.expect(sh != null);
    try std.testing.expect(StdioTransport.commandExists("/bin/sh"));
    try std.testing.expect(!StdioTransport.commandExists("definitely-not-a-real-lsp-binary-zikky"));
}

test "StdioTransport round-trips framed LSP initialize and publishDiagnostics over real child pipes" {
    const a = std.testing.allocator;
    const io = std.testing.io;

    const script =
        \\import sys, json
        \\def read_msg():
        \\    length = 0
        \\    while True:
        \\        line = sys.stdin.buffer.readline()
        \\        if not line: return None
        \\        if line in (b'\r\n', b'\n'): break
        \\        if line.lower().startswith(b'content-length:'):
        \\            length = int(line.split(b':', 1)[1].strip())
        \\    return json.loads(sys.stdin.buffer.read(length).decode('utf-8'))
        \\def send_msg(obj):
        \\    body = json.dumps(obj).encode('utf-8')
        \\    sys.stdout.buffer.write(f'Content-Length: {len(body)}\r\n\r\n'.encode('ascii') + body)
        \\    sys.stdout.buffer.flush()
        \\while True:
        \\    m = read_msg()
        \\    if m is None: break
        \\    method = m.get('method')
        \\    if method == 'initialize':
        \\        send_msg({'jsonrpc':'2.0','id':m['id'],'result':{'capabilities':{'textDocumentSync':1,'hoverProvider':True}}})
        \\    elif method == 'textDocument/didOpen':
        \\        uri = m['params']['textDocument']['uri']
        \\        send_msg({'jsonrpc':'2.0','method':'textDocument/publishDiagnostics','params':{'uri':uri,'diagnostics':[{'range':{'start':{'line':1,'character':2}},'severity':1,'message':'cannot find symbol'}]}})
        \\    elif method == 'exit':
        \\        break
    ;

    var tr = StdioTransport.init(a, io, null);
    defer tr.deinit();

    var st = lsp.LspState{};
    st.attachTransport(tr.transport());
    st.syncActiveFile("Main.java", "/tmp/Main.java");

    const mock_spec = lsp.ServerSpec{
        .name = "mock-java-lsp",
        .command = &.{ "python3", "-u", "-c", script },
    };

    try tr.transport().start(tr.transport().ctx, mock_spec, "/tmp");
    st.status = .starting;
    st.server_name = mock_spec.name;
    const init_req = try protocol.encodeInitialize(a, 1, "file:///tmp");
    defer a.free(init_req);
    try tr.transport().send(tr.transport().ctx, init_req);

    // Wait for InitializeResult from the child process.
    var wait: usize = 0;
    while (wait < 200 and st.status != .ready) : (wait += 1) {
        const msgs = tr.drainMessages(a);
        defer tr.freeMessages(a, msgs);
        for (msgs) |m| st.handleMessage(a, m);
        if (st.status != .ready) _ = usleep(10_000);
    }
    try std.testing.expectEqual(lsp.ServerStatus.ready, st.status);
    try std.testing.expect(st.capabilities.hover);

    // Send didOpen and wait for real publishDiagnostics over stdio.
    st.didOpen(a, "/tmp/Main.java", "java", 1, "class Main { int x = nope; }");
    wait = 0;
    while (wait < 200 and st.activeDiagnostics().errors == 0) : (wait += 1) {
        const msgs = tr.drainMessages(a);
        defer tr.freeMessages(a, msgs);
        for (msgs) |m| st.handleMessage(a, m);
        if (st.activeDiagnostics().errors == 0) _ = usleep(10_000);
    }
    try std.testing.expectEqual(@as(u32, 1), st.activeDiagnostics().errors);
    try std.testing.expectEqualStrings("cannot find symbol", st.activeDiagnosticAtLine(1).?.message());

    st.stop();
    try std.testing.expectEqual(lsp.ServerStatus.off, st.status);
}

test "StdioTransport round-trips hover, completion, definition, references, formatting, rename, and codeAction" {
    const a = std.testing.allocator;
    const io = std.testing.io;

    const script =
        \\import sys, json
        \\def read_msg():
        \\    length = 0
        \\    while True:
        \\        line = sys.stdin.buffer.readline()
        \\        if not line: return None
        \\        if line in (b'\r\n', b'\n'): break
        \\        if line.lower().startswith(b'content-length:'):
        \\            length = int(line.split(b':', 1)[1].strip())
        \\    return json.loads(sys.stdin.buffer.read(length).decode('utf-8'))
        \\def send_msg(obj):
        \\    body = json.dumps(obj).encode('utf-8')
        \\    sys.stdout.buffer.write(f'Content-Length: {len(body)}\r\n\r\n'.encode('ascii') + body)
        \\    sys.stdout.buffer.flush()
        \\while True:
        \\    m = read_msg()
        \\    if m is None: break
        \\    method = m.get('method')
        \\    rid = m.get('id')
        \\    if method == 'initialize':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':{'capabilities':{
        \\            'textDocumentSync':1,'hoverProvider':True,
        \\            'completionProvider':{'triggerCharacters':['.']},
        \\            'definitionProvider':True,'referencesProvider':True,
        \\            'documentFormattingProvider':True,'renameProvider':True,'codeActionProvider':True
        \\        }}})
        \\    elif method == 'textDocument/hover':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':{'contents':{'kind':'markdown','value':'```java\nint count\n```\nItem counter.'}}})
        \\    elif method == 'textDocument/completion':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':{'isIncomplete':False,'items':[{'label':'count','kind':6,'detail':'int'}]}})
        \\    elif method == 'textDocument/definition':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':{'uri':'file:///tmp/Main.java','range':{'start':{'line':0,'character':13},'end':{'line':0,'character':18}}}})
        \\    elif method == 'textDocument/references':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':[
        \\            {'uri':'file:///tmp/Main.java','range':{'start':{'line':0,'character':13},'end':{'line':0,'character':18}}},
        \\            {'uri':'file:///tmp/Main.java','range':{'start':{'line':1,'character':7},'end':{'line':1,'character':12}}}
        \\        ]})
        \\    elif method == 'textDocument/formatting':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':[{'range':{'start':{'line':0,'character':0},'end':{'line':0,'character':5}},'newText':'class'}]})
        \\    elif method == 'textDocument/rename':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':{'changes':{'file:///tmp/Main.java':[{'range':{'start':{'line':0,'character':13},'end':{'line':0,'character':18}},'newText':'total'}]}}})
        \\    elif method == 'textDocument/codeAction':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':[{'title':'Rename to total','kind':'quickfix','edit':{'changes':{'file:///tmp/Main.java':[{'range':{'start':{'line':0,'character':13},'end':{'line':0,'character':18}},'newText':'total'}]}}}]})
        \\    elif method == 'shutdown':
        \\        send_msg({'jsonrpc':'2.0','id':rid,'result':None})
        \\    elif method == 'exit':
        \\        break
    ;

    var tr = StdioTransport.init(a, io, null);
    defer tr.deinit();

    var st = lsp.LspState{};
    st.attachTransport(tr.transport());
    st.syncActiveFile("Main.java", "/tmp/Main.java");

    const mock_spec = lsp.ServerSpec{ .name = "mock-full-lsp", .command = &.{ "python3", "-u", "-c", script } };
    try tr.transport().start(tr.transport().ctx, mock_spec, "/tmp");
    st.status = .starting;
    st.server_name = mock_spec.name;
    const init_req = try protocol.encodeInitialize(a, 1, "file:///tmp");
    defer a.free(init_req);
    try tr.transport().send(tr.transport().ctx, init_req);

    var wait: usize = 0;
    while (wait < 200 and st.status != .ready) : (wait += 1) {
        const msgs = tr.drainMessages(a);
        defer tr.freeMessages(a, msgs);
        for (msgs) |m| st.handleMessage(a, m);
        if (st.status != .ready) _ = usleep(10_000);
    }
    try std.testing.expectEqual(lsp.ServerStatus.ready, st.status);
    try std.testing.expect(st.capabilities.hover and st.capabilities.completion and st.capabilities.definition and st.capabilities.references and st.capabilities.formatting and st.capabilities.rename and st.capabilities.code_action);
    try std.testing.expect(st.capabilities.isCompletionTrigger('.'));

    const uri = "file:///tmp/Main.java";
    const pos = protocol.Position{ .line = 0, .character = 14 };
    const reqs = [_][]u8{
        try features.encodeHover(a, 2, uri, pos),
        try features.encodeCompletionContext(a, 3, uri, pos, .invoked, null),
        try features.encodeDefinition(a, 4, uri, pos),
        try features.encodeReferences(a, 5, uri, pos, true),
        try features.encodeFormatting(a, 6, uri, 4, true),
        try features.encodeRename(a, 7, uri, pos, "total"),
        try features.encodeCodeAction(a, 8, uri, .{ .start = pos, .end = pos }, null),
    };
    defer for (reqs) |r| a.free(r);
    for (reqs) |r| try std.testing.expect(st.sendRaw(r));

    var got_mask: u8 = 0;
    wait = 0;
    while (wait < 200 and got_mask != 0b1111111) : (wait += 1) {
        const msgs = tr.drainMessages(a);
        defer tr.freeMessages(a, msgs);
        for (msgs) |m| {
            const rid = (protocol.parseResponseId(a, m) catch null) orelse continue;
            switch (rid) {
                2 => {
                    var h = features.HoverInfo{};
                    try std.testing.expect(try features.parseHoverInto(a, m, &h));
                    try std.testing.expectEqualStrings("int count\nItem counter.", h.text());
                    got_mask |= 1 << 0;
                },
                3 => {
                    var cl = features.CompletionList{};
                    try features.parseCompletionFilteredInto(a, m, "cou", &cl);
                    try std.testing.expectEqual(@as(usize, 1), cl.count);
                    try std.testing.expectEqualStrings("count", cl.items[0].displayName());
                    got_mask |= 1 << 1;
                },
                4 => {
                    var locs = features.LocationList{};
                    try features.parseLocationsInto(a, m, &locs);
                    try std.testing.expectEqual(@as(usize, 1), locs.count);
                    got_mask |= 1 << 2;
                },
                5 => {
                    var locs = features.LocationList{};
                    try features.parseLocationsInto(a, m, &locs);
                    try std.testing.expectEqual(@as(usize, 2), locs.count);
                    got_mask |= 1 << 3;
                },
                6 => {
                    const edits = try features.parseTextEditsResult(a, m);
                    defer features.freeTextEdits(a, edits);
                    try std.testing.expectEqual(@as(usize, 1), edits.len);
                    got_mask |= 1 << 4;
                },
                7 => {
                    var we = (try features.parseWorkspaceEditResult(a, m)).?;
                    defer we.deinit(a);
                    try std.testing.expectEqual(@as(usize, 1), we.files.len);
                    got_mask |= 1 << 5;
                },
                8 => {
                    const acts = try features.parseCodeActionsResult(a, m);
                    defer features.freeCodeActions(a, acts);
                    try std.testing.expectEqual(@as(usize, 1), acts.len);
                    try std.testing.expectEqualStrings("Rename to total", acts[0].title);
                    got_mask |= 1 << 6;
                },
                else => {},
            }
        }
        if (got_mask != 0b1111111) _ = usleep(10_000);
    }
    try std.testing.expectEqual(@as(u8, 0b1111111), got_mask);
    st.stop();
    try std.testing.expectEqual(lsp.ServerStatus.off, st.status);
}

test "StdioTransport talks cleanly to real clangd when installed" {
    if (!StdioTransport.commandExists("clangd")) return;
    const a = std.testing.allocator;
    const io = std.testing.io;

    var tr = StdioTransport.init(a, io, null);
    defer tr.deinit();

    var st = lsp.LspState{};
    st.attachTransport(tr.transport());
    st.syncActiveFile("sample.c", "/tmp/zikky_clangd_test.c");
    st.startServer(a, "/tmp");

    var wait: usize = 0;
    while (wait < 400 and st.status != .ready) : (wait += 1) {
        const msgs = tr.drainMessages(a);
        defer tr.freeMessages(a, msgs);
        for (msgs) |m| st.handleMessage(a, m);
        if (st.status != .ready) _ = usleep(10_000);
    }
    try std.testing.expectEqual(lsp.ServerStatus.ready, st.status);
    try std.testing.expect(st.capabilities.hover);
    try std.testing.expect(st.capabilities.completion);
    try std.testing.expect(st.capabilities.definition);

    const src = "int add_nums(int a, int b) { return a + b; }\nint main(void) { return add_nums(1, 2); }\n";
    st.didOpen(a, "/tmp/zikky_clangd_test.c", "c", 1, src);

    const hover_id = st.nextRequestId();
    const def_id = st.nextRequestId();
    const hover_req = try features.encodeHover(a, hover_id, "file:///tmp/zikky_clangd_test.c", .{ .line = 1, .character = 26 });
    defer a.free(hover_req);
    const def_req = try features.encodeDefinition(a, def_id, "file:///tmp/zikky_clangd_test.c", .{ .line = 1, .character = 26 });
    defer a.free(def_req);
    try std.testing.expect(st.sendRaw(hover_req));
    try std.testing.expect(st.sendRaw(def_req));

    var got_hover = false;
    var got_def = false;
    wait = 0;
    while (wait < 400 and (!got_hover or !got_def)) : (wait += 1) {
        const msgs = tr.drainMessages(a);
        defer tr.freeMessages(a, msgs);
        for (msgs) |m| {
            if (protocol.parseResponseId(a, m) catch null) |rid| {
                if (rid == hover_id) {
                    var h = features.HoverInfo{};
                    if (try features.parseHoverInto(a, m, &h)) {
                        try std.testing.expect(std.mem.indexOf(u8, h.text(), "add_nums") != null);
                        got_hover = true;
                    }
                    continue;
                }
                if (rid == def_id) {
                    var locs = features.LocationList{};
                    try features.parseLocationsInto(a, m, &locs);
                    try std.testing.expect(locs.count >= 1);
                    try std.testing.expectEqual(@as(u32, 0), locs.items[0].range.start.line);
                    got_def = true;
                    continue;
                }
            }
            st.handleMessage(a, m);
        }
        if (!got_hover or !got_def) _ = usleep(10_000);
    }
    try std.testing.expect(got_hover);
    try std.testing.expect(got_def);

    st.stop();
    try std.testing.expectEqual(lsp.ServerStatus.off, st.status);
}
