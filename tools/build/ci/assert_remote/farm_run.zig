//! `assert_remote run`, the first line of the buck2-farm action
//! (.github/actions/buck2-farm/action.yml): runs one buck2 command, once.
//!
//!     assert_remote run --log <file> -- <buck2> <subcommand> [args...]
//!
//! The command's stdout and stderr are merged and copied, as they arrive, to
//! this program's stdout (the job log) and to a new file at `--log`, as
//! `2>&1 | tee` would; the action's second line reads that file. The exit code
//! is buck2's own, or 128 plus the signal that ended it; 2 for a wrong command
//! line, or a log that cannot be written or a command that cannot be started
//! (with the reason on stderr). A failed run is final whatever failed it, a
//! lost connection to the farm included: nothing here runs it again, waits for
//! the farm or watches its connections, and a run that stalls ends at its
//! step's own `timeout-minutes`.

const std = @import("std");
const posix = std.posix;

/// How a run ended.
pub const End = union(enum) {
    exited: u8,
    signal: u32,
};

/// The exit code for a run that ended as `end`: buck2's own, or 128 plus the signal.
pub fn exitCode(end: End) u8 {
    return switch (end) {
        .exited => |c| c,
        .signal => |s| @truncate(128 +% s),
    };
}

/// What `assert_remote run` was given.
pub const Args = struct {
    log: []const u8,
    /// The program and its arguments: the program and its subcommand at least.
    command: []const [:0]const u8,
};

/// The arguments after `run`, or null when they are not
/// `--log <file> -- <program> <subcommand> [args...]` with a non-empty file.
pub fn parseArgs(args: []const [:0]const u8) ?Args {
    if (args.len < 5) return null;
    if (!std.mem.eql(u8, args[0], "--log") or !std.mem.eql(u8, args[2], "--")) return null;
    if (args[1].len == 0) return null;
    return .{ .log = args[1], .command = args[3..] };
}

pub const usage = "usage: assert_remote run --log <file> -- <buck2> <subcommand> [args...]\n";

/// Runs `argv` with stdout and stderr on one pipe, copying what it writes to
/// fd 1 and to a new file at `log` as it arrives, and waits for it.
pub fn runTee(a: std.mem.Allocator, argv: []const [:0]const u8, log: []const u8) !End {
    const argv_z = try a.allocSentinel(?[*:0]const u8, argv.len, null);
    defer a.free(argv_z);
    for (argv, 0..) |arg, i| argv_z[i] = arg.ptr;
    const envp = try a.allocSentinel(?[*:0]const u8, std.os.environ.len, null);
    defer a.free(envp);
    for (std.os.environ, 0..) |e, i| envp[i] = e;

    var file = try std.fs.cwd().createFile(log, .{});
    defer file.close();

    const pipe = try posix.pipe2(.{ .CLOEXEC = true });
    const pid = posix.fork() catch |e| {
        posix.close(pipe[0]);
        posix.close(pipe[1]);
        return e;
    };
    if (pid == 0) {
        posix.dup2(pipe[1], 1) catch posix.exit(127);
        posix.dup2(pipe[1], 2) catch posix.exit(127);
        const err = posix.execvpeZ(argv_z[0].?, argv_z, envp);
        var msg_buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&msg_buf, "assert_remote run: cannot run {s}: {s}\n", .{ argv[0], @errorName(err) }) catch "assert_remote run: cannot run the command\n";
        _ = posix.write(2, msg) catch {};
        posix.exit(127);
    }
    posix.close(pipe[1]);
    defer posix.close(pipe[0]);

    var chunk: [64 * 1024]u8 = undefined;
    var write_error: ?anyerror = null;
    while (true) {
        const n = try posix.read(pipe[0], &chunk);
        if (n == 0) break;
        // The job log is a copy: a closed stdout must not stop the run or its log.
        writeAllFd(1, chunk[0..n]);
        if (write_error == null) file.writeAll(chunk[0..n]) catch |e| {
            write_error = e;
        };
    }
    const status = posix.waitpid(pid, 0).status;
    if (write_error) |e| return e;
    if (posix.W.IFEXITED(status)) return .{ .exited = posix.W.EXITSTATUS(status) };
    return .{ .signal = posix.W.TERMSIG(status) };
}

fn writeAllFd(fd: posix.fd_t, bytes: []const u8) void {
    var rest = bytes;
    while (rest.len > 0) {
        const n = posix.write(fd, rest) catch return;
        if (n == 0) return;
        rest = rest[n..];
    }
}

/// `assert_remote run <args>`: the header says what it does. `args` are the
/// arguments after `run`; messages go to `w` (stderr).
pub fn main(a: std.mem.Allocator, args: []const [:0]const u8, w: *std.Io.Writer) !u8 {
    const p = parseArgs(args) orelse {
        try w.writeAll(usage);
        try w.flush();
        return 2;
    };
    const end = runTee(a, p.command, p.log) catch |e| {
        try w.print("buck2-farm: cannot run the command or write {s}: {s}\n", .{ p.log, @errorName(e) });
        try w.flush();
        return 2;
    };
    switch (end) {
        .exited => {},
        .signal => |s| {
            try w.print("buck2-farm: buck2 was ended by signal {d}\n", .{s});
            try w.flush();
        },
    }
    return exitCode(end);
}
