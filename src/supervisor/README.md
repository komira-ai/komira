# supervisor

Run one child process and watch it. `Supervisor.spawn` starts a `ChildSpec`
(an absolute path and arguments, optionally a closed environment, an
environment overlaid on this process's own, and a working directory) with
`posix_spawn`, capturing stdout and stderr on two separate pipes;
`drain_pipe` reads one to end of file, `wait_exit` reaps the child into an
`ExitInfo` (exit code, signal, and the shell's `128 + signal` code), and
`terminate(grace_ms)` sends SIGTERM, waits up to the grace period, then
sends SIGKILL. By default signals go to the child's pid, so a grandchild the
child spawned itself is not signalled (with a shell command, `exec` the last
command to make it the signalled process). A spec with
`set_own_process_group()` makes the child lead its own process group, and
`terminate` / `terminate_with(sig, grace_ms, reap_orphans)` then signal the
whole group and wait for it to empty; `set_default_signals()` starts the
child with every signal at its default action instead of inheriting this
process's ignored ones. A reaped child leaves no zombie, and a second
`terminate` returns the cached result. `watch_process_exit` makes a child's exit a
reactor event (`pidfd` on Linux, `EVFILT_PROC` on macOS) instead of a SIGCHLD
handler; `spawn_detached` starts a long-lived child that
inherits this process's stdin, stdout and stderr (no pipes); `proc_probe_children`
asks whether this process has any child, without reaping one.

For a process that runs as a container's PID 1 (or supervises a job tree):
`install_stop_signal_handler` catches SIGTERM and SIGINT into a latch that
`take_stop_signal` reads and clears (without a handler the kernel drops both
for a namespace's init); `adopt_orphans` makes the orphans of the tree come
to this process (PID 1 already receives them; on Linux it becomes a child
subreaper); `Supervisor.reap_orphans` collects the exited ones, leaving the
Supervisor's own child to `wait_exit`. Use it only in a process that owns
every child it has.

One child per `Supervisor`. It does not restart a child, does not time one out
by itself (`run_with_timeout` below does), and accepts resource limits (`RLimit`) without applying them yet.
`spawn` returns the pid, or a negative errno when nothing was started.

A spec with `set_stdin_pipe()` gives the child a stdin pipe: `write_stdin` writes every byte of a string (it returns the count or a negative errno), `close_stdin` ends the child's input (a write blocks while the pipe is full and the child is not reading), and `read_blocking(fd)` is one blocking read of a capture pipe (`eof` when every writer has closed it, `would_block` only if the descriptor was made non-blocking). All three pipes are created close-on-exec, so a child spawned later, on any thread, does not hold an end open. A write blocks while the pipe is full (about 64 KiB on Linux): a single thread that writes more than that to a child that answers on stdout deadlocks, the child blocked writing stdout and the parent blocked writing stdin, so drain stdout from another thread or write in small pieces. A write that fails with `-EPIPE` part-way does not report how many bytes went out. A write to a child that has closed its stdin or exited returns `-EPIPE` and never raises SIGPIPE in the calling process (on Linux the signal is blocked for the call and a SIGPIPE the call raised is consumed; on macOS, where the signal is raised for the whole process, the descriptor is marked `F_SETNOSIGPIPE` so none is raised). `wait_readable(fd, timeout_ms)` waits until a read of a capture pipe would not block: 1 when data, end of file or an error is waiting, 0 when `timeout_ms` passes first (a negative value waits without limit), a negative errno on failure. If the parent has fd 0, 1 or 2 closed, the pipe ends `pipe()` hands out at those numbers are moved above 2 before the child's descriptors are wired, so the child still gets its stdin, stdout and stderr.

`run_with_timeout(spec, limit_ms, max_output_bytes)` runs a command to its end and returns a `RunOutput`: the `ExitInfo`, `timed_out`, the kept `stdout` and `stderr`, and `stdout_bytes` / `stderr_bytes`, every byte read from each stream (`stdout_cut()` / `stderr_cut()` say whether a stream held more than was kept). The command leads its own process group and reads an empty stdin. At most `max_output_bytes` of each stream are kept; the rest is read and counted, so the command never blocks on a full pipe. When the command exits, whatever it left running in its group is killed, so the output ends. If the run is not complete after `limit_ms` (monotonic clock), the whole group is killed with SIGKILL and the result says `timed_out`. A negative argument, or a command that cannot start, raises.

`LaunchedChild.spawn(spec, launch)` starts a `ChildSpec` with its stdin, stdout and stderr on three descriptors the caller opened (`ChildStdio`; one descriptor may serve more than one stream, and the caller keeps and closes its own), and as a `Launch` says: `set_ids(ChildIds(uid, gid, groups))` runs it as that user with exactly those supplementary groups (the groups, then the gid, then the uid, real, effective and saved, before the working directory is entered, so the directory is entered as that user; it needs root, or CAP_SETUID and CAP_SETGID), `set_new_session()` makes it lead a new session and process group (`setsid`), which `signal_group` reaches, and on macOS `set_disclaim_responsibility()` makes the program answer to the privacy controls (TCC) for itself instead of for this process (`responsible_pid` reads who answers; elsewhere the launch is refused with `-ENOTSUP`). It forks, since `posix_spawn` cannot change the user; the path is used as given, with no PATH search. `spawn` returns the pid, or a negative errno with nothing left running, the errno of the step that failed in the child included (a missing program is `-ENOENT`, ids the caller may not take `-EPERM`). `wait_exit` reaps the child into an `ExitInfo`.

`process_identity(pid)` names one process by its pid and its start time (`/proc/<pid>/stat` on Linux, `proc_pidinfo` on macOS), and `ProcessIdentity.alive()` says whether that process still runs: a pid since reused by another process, a zombie and a reaped process all answer `False`.

## Examples

Capture both streams separately and read the exit code:

```mojo module
from std.testing import assert_equal, assert_true
from supervisor import ChildSpec, Supervisor


def main() raises:
    var sup = Supervisor()
    var pid = sup.spawn(ChildSpec.shell("echo out-1; echo err-1 >&2; echo out-2; exit 3"))
    assert_true(pid > 0)
    var out = sup.drain_pipe(sup.stdout_fd())
    var err = sup.drain_pipe(sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    assert_equal(out, "out-1\nout-2\n")
    assert_equal(err, "err-1\n")
    assert_equal(info.exit_code, 3)
    assert_equal(info.signal, -1)
```

Arguments and a closed environment (the child sees only what is passed):

```mojo module
from std.testing import assert_equal, assert_true
from supervisor import ChildSpec, Supervisor


def main() raises:
    var spec = ChildSpec("/bin/sh")
    spec.with_arg("-c")
    spec.with_arg('echo "$GREETING ${HOME:-no-home}"')
    var env: List[String] = ["GREETING=hello"]
    spec.set_env(env^)

    var sup = Supervisor()
    assert_true(sup.spawn(spec) > 0)
    assert_equal(sup.drain_pipe(sup.stdout_fd()), "hello no-home\n")
    _ = sup.drain_pipe(sup.stderr_fd())
    assert_equal(sup.wait_exit().exit_code, 0)
    sup.close()
```

Stop a long-running child:

```mojo module
from std.testing import assert_equal, assert_true
from supervisor import ChildSpec, SIGTERM, Supervisor


def main() raises:
    var sup = Supervisor()
    assert_true(sup.spawn(ChildSpec.shell("exec sleep 30")) > 0)
    var info = sup.terminate(2000)  # SIGTERM; SIGKILL only if still alive after 2 s
    assert_equal(info.signal, SIGTERM)
    assert_equal(info.shell_code, 143)  # 128 + SIGTERM
    assert_equal(sup.terminate(2000).shell_code, 143)  # cached, not signalled again
    sup.close()
```

A path that does not exist starts nothing and says why:

```mojo module
from std.testing import assert_true
from supervisor import ChildSpec, Supervisor


def main() raises:
    var sup = Supervisor()
    var rc = sup.spawn(ChildSpec("/nonexistent/komira-readme-binary"))
    assert_true(rc < 0)  # -errno
    sup.close()
```

Write to the child's stdin and read its answers as they come:

```mojo module
from std.testing import assert_equal, assert_true
from supervisor import ChildSpec, Supervisor


def main() raises:
    var spec = ChildSpec.shell("while IFS= read -r l; do echo \"echo $l\"; done")
    spec.set_stdin_pipe()
    var sup = Supervisor()
    assert_true(sup.spawn(spec) > 0)
    assert_true(sup.write_stdin("ping\n") > 0)
    var chunk = sup.read_blocking(sup.stdout_fd())  # one blocking read
    assert_equal(chunk.text, "echo ping\n")
    sup.close_stdin()  # the child reads end of file and exits
    assert_equal(sup.drain_pipe(sup.stdout_fd()), "")
    _ = sup.drain_pipe(sup.stderr_fd())
    assert_equal(sup.wait_exit().exit_code, 0)
    sup.close()
```

Run a command under a time limit and an output cap:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from supervisor import ChildSpec, SIGKILL, run_with_timeout


def main() raises:
    var r = run_with_timeout(ChildSpec.shell("printf 0123456789; exit 2"), 60000, 4)
    assert_false(r.timed_out)
    assert_equal(r.exit.exit_code, Int32(2))
    assert_equal(r.stdout, "0123")  # the first 4 bytes
    assert_equal(r.stdout_bytes, 10)
    assert_true(r.stdout_cut())

    var slow = run_with_timeout(ChildSpec.shell("exec sleep 30"), 100, 4096)
    assert_true(slow.timed_out)
    assert_equal(slow.exit.signal, SIGKILL)  # killed with its process group
```

Start a child as a `Launch` says (here on this process's own stdin, stdout and
stderr, in a new session) and name it by its identity:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from supervisor import ChildSpec, ChildStdio, Launch, LaunchedChild, process_identity


def main() raises:
    var launch = Launch(ChildStdio(0, 1, 2))  # the descriptors the child gets
    launch.set_new_session()  # setsid: it leads a new session and process group
    var child = LaunchedChild()
    var pid = child.spawn(ChildSpec.shell("exit 3"), launch)
    assert_true(pid > 0)
    assert_equal(child.process_group(), pid)
    var id = process_identity(pid)  # its pid and start time
    assert_true(Bool(id))
    assert_equal(child.wait_exit().exit_code, 3)
    assert_false(id.value().alive())  # reaped: that process is gone
```
