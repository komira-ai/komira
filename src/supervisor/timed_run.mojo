# =============================================================================
# supervisor.timed_run -- run a command to its end under a time limit and an
# output cap.
# =============================================================================
#
#   run_with_timeout(spec, limit_ms, max_output_bytes) raises -> RunOutput
#
# The command leads a process group of its own, and its stdin is a pipe closed
# at once (it reads an empty input). One thread reads both capture pipes
# without blocking, keeps the first `max_output_bytes` of each, and reads and
# counts the rest without keeping it, so a command that writes more than a
# pipe holds is never stuck on a full pipe. When the command exits, whatever
# it left running in its group is killed with SIGKILL, so the output reaches
# its end. The run is complete when the command has been reaped and both
# pipes have reached their end.
#
# If the run is not complete `limit_ms` after the start, the whole group is
# killed with SIGKILL, the command is reaped, and the output read until then
# (and what the killed group left in the pipes) is returned with `timed_out`
# set. The limit is on the monotonic clock.
#
# Memory is bounded by construction: one read buffer of `_CHUNK` bytes, and
# at most `max_output_bytes` kept per stream.
#
# No pointer type crosses this file's surface: the reads go through
# proc_ffi's scalar thunks into a List this file owns.
# =============================================================================

from clock import now_ns

from .proc_ffi import (
    SIGKILL,
    proc_kill_group,
    proc_read_avail,
    proc_set_nonblocking,
    proc_wait_readable,
)
from .supervisor import ChildSpec, ExitInfo, Supervisor, _sleep_ms

# The size of the one read buffer.
comptime _CHUNK: Int = 65536
# The longest one wait for output or for the exit lasts, in milliseconds: the
# exit is looked at at least this often.
comptime _TICK_MS: Int = 5
# The most reads after a timeout: a pipe buffer's worth of reads, many times.
comptime _LAST_READS: Int = 64


struct RunOutput(Movable):
    """What `run_with_timeout` returns.

    `exit` is how the command ended (`SIGKILL` when the limit killed it).
    `stdout` and `stderr` hold the first `max_output_bytes` bytes of each
    stream, byte for byte (a cut may split a multi-byte character; nothing is
    decoded). `stdout_bytes` and `stderr_bytes` count every byte the command
    wrote that was read, kept or not (on a timeout, what was read up to
    the kill), so `stdout_cut()` and `stderr_cut()` say whether a
    stream was cut."""

    var exit: ExitInfo
    var timed_out: Bool
    var stdout: String
    var stderr: String
    var stdout_bytes: Int
    var stderr_bytes: Int

    def __init__(
        out self,
        exit: ExitInfo,
        timed_out: Bool,
        var stdout: String,
        var stderr: String,
        stdout_bytes: Int,
        stderr_bytes: Int,
    ):
        self.exit = exit
        self.timed_out = timed_out
        self.stdout = stdout^
        self.stderr = stderr^
        self.stdout_bytes = stdout_bytes
        self.stderr_bytes = stderr_bytes

    def stdout_cut(self) -> Bool:
        """Whether stdout held more than was kept."""
        return self.stdout_bytes > self.stdout.byte_length()

    def stderr_cut(self) -> Bool:
        """Whether stderr held more than was kept."""
        return self.stderr_bytes > self.stderr.byte_length()


struct _Capped(Movable):
    """One capture pipe: the bytes kept (at most `cap`), the count of every
    byte read, and whether the pipe has reached its end."""

    var fd: Int32
    var kept: List[UInt8]
    var total: Int
    var cap: Int
    var done: Bool

    def __init__(out self, fd: Int32, cap: Int):
        self.fd = fd
        self.kept = List[UInt8]()
        self.total = 0
        self.cap = cap
        self.done = False

    def read_once(mut self, mut buf: List[UInt8]) -> Bool:
        """One non-blocking read. True when it read bytes or reached the end
        (progress); a read error ends the pipe too."""
        if self.done:
            return False
        var r = proc_read_avail(self.fd, buf, _CHUNK)
        if r.bytes > 0:
            var room = self.cap - len(self.kept)
            if room > 0:
                self.kept.extend(Span[UInt8](buf)[0 : min(room, r.bytes)])
            self.total += r.bytes
            return True
        if r.would_block:
            return False
        self.done = True
        return True

    def text(self) -> String:
        """The bytes kept, byte for byte."""
        return String(unsafe_from_utf8=Span(self.kept))


def _now_ms() -> Int:
    return Int(now_ns() // UInt64(1_000_000))


def run_with_timeout(
    var spec: ChildSpec, limit_ms: Int, max_output_bytes: Int
) raises -> RunOutput:
    """Run `spec` to its end, for at most `limit_ms` milliseconds, keeping at
    most `max_output_bytes` of each output stream (see the file header).

    The spec is changed before the start: the command leads its own process
    group and its stdin is an empty pipe. Raises when `limit_ms` or
    `max_output_bytes` is negative, and when the command cannot start (the
    message names the path and the errno)."""
    if limit_ms < 0:
        raise Error(
            "run_with_timeout: limit_ms is "
            + String(limit_ms)
            + "; it must be 0 or more"
        )
    if max_output_bytes < 0:
        raise Error(
            "run_with_timeout: max_output_bytes is "
            + String(max_output_bytes)
            + "; it must be 0 or more"
        )
    spec.set_own_process_group()
    spec.set_stdin_pipe()
    var deadline = _now_ms() + limit_ms
    var sup = Supervisor()
    var pid = sup.spawn(spec)
    if pid < Int32(0):
        raise Error(
            "run_with_timeout: cannot start "
            + spec.path
            + ": errno "
            + String(-pid)
        )
    sup.close_stdin()
    var group = sup.process_group()
    var out = _Capped(sup.stdout_fd(), max_output_bytes)
    var err = _Capped(sup.stderr_fd(), max_output_bytes)
    _ = proc_set_nonblocking(out.fd)
    _ = proc_set_nonblocking(err.fd)
    var buf = List[UInt8](length=_CHUNK, fill=UInt8(0))
    var exited = False
    var timed_out = False
    while True:
        var progressed = out.read_once(buf)
        progressed = err.read_once(buf) or progressed
        if not exited:
            if sup.try_wait().collected:
                exited = True
                progressed = True
                # What it left running holds the pipes open: it goes now.
                _ = proc_kill_group(group, SIGKILL)
        if exited and out.done and err.done:
            break
        var left = deadline - _now_ms()
        if left <= 0:
            timed_out = True
            break
        if not progressed:
            var wait_ms = min(left, _TICK_MS)
            var fd = out.fd if not out.done else (err.fd if not err.done else Int32(-1))
            if fd >= Int32(0):
                _ = proc_wait_readable(fd, wait_ms)
            else:
                _sleep_ms(wait_ms)
    if timed_out and not exited:
        _ = proc_kill_group(group, SIGKILL)
        # The command itself too, in case it left its group: the reap below
        # must not wait for it.
        _ = sup.signal(SIGKILL)
    var info = sup.wait_exit()
    if timed_out:
        # What the killed group wrote before it died is read, bounded: a
        # writer that left the group cannot keep this loop going.
        for _ in range(_LAST_READS):
            if not (out.read_once(buf) or err.read_once(buf)):
                break
    sup.close()
    return RunOutput(
        info, timed_out, out.text(), err.text(), out.total, err.total
    )
