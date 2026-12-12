# =============================================================================
# komira_sql_shell_e2e/harness.mojo -- komira-sql as a child process
# =============================================================================
#
# Starts the `komira-sql` program the test was given (staged at
# `komira-sql/`, its runnable directory) as a child process through
# `supervisor`, with libkomira at `--libkomira` (staged at `libkomira/`), its
# temporary directory (TMPDIR) a directory of the test's own, and every
# signal at its default action. `run_shell` writes the input, closes it,
# and waits for the end; `ShellProcess` keeps the child running, so a test
# can read its output as it comes and send it SIGINT.
"""komira-sql run as a child process, its input written and its output read
by the test."""

from std.sys import CompilationTarget

from runtime_paths import data_path
from supervisor import SIGINT, ChildSpec, ExitInfo, Supervisor


def komira_sql_path() raises -> String:
    """The staged program."""
    return data_path("komira-sql/komira-sql")


def libkomira_path() raises -> String:
    """The staged libkomira."""
    comptime if CompilationTarget.is_macos():
        return data_path("libkomira/libkomira.dylib")
    else:
        return data_path("libkomira/libkomira.so")


def shell_spec(args: List[String], tmpdir: String) raises -> ChildSpec:
    """The child: komira-sql with `--libkomira` and then `args`, TMPDIR set
    to `tmpdir`, its input a pipe, its signals at their defaults."""
    var spec = ChildSpec(komira_sql_path())
    spec.with_arg("--libkomira")
    spec.with_arg(libkomira_path())
    for a in args:
        spec.with_arg(a)
    spec.set_env_over_inherited(["TMPDIR=" + tmpdir])
    spec.set_stdin_pipe()
    spec.set_default_signals()
    return spec^


struct Ran(Movable):
    """How a run of komira-sql ended: its exit status (-1 when a signal
    ended it), the signal (-1 when none), and its output and error text (the
    bytes as written)."""

    var status: Int
    var signal: Int
    var out: String
    var err: String

    def __init__(out self, info: ExitInfo, var out: String, var err: String):
        self.status = Int(info.exit_code)
        self.signal = Int(info.signal)
        self.out = out^
        self.err = err^


def run_shell(args: List[String], input: String, tmpdir: String) raises -> Ran:
    """Runs komira-sql with `args` and `input` on its standard input, which
    is then closed, until it exits."""
    var sup = Supervisor()
    if sup.spawn(shell_spec(args, tmpdir)) <= 0:
        raise Error("komira-sql did not start: " + komira_sql_path())
    if input.byte_length() > 0:
        _ = sup.write_stdin(input)
    sup.close_stdin()
    var both = sup.drain_both(sup.stdout_fd(), sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    return Ran(info, both[0], both[1])


struct ShellProcess(Movable):
    """A running komira-sql: write its input, wait for text on its output,
    send it SIGINT, and collect how it ended."""

    var _sup: Supervisor
    var out: String
    """The output read so far."""

    def __init__(out self, args: List[String], tmpdir: String) raises:
        self._sup = Supervisor()
        self.out = String("")
        if self._sup.spawn(shell_spec(args, tmpdir)) <= 0:
            raise Error("komira-sql did not start: " + komira_sql_path())

    def write(mut self, text: String):
        _ = self._sup.write_stdin(text)

    def close_input(mut self):
        self._sup.close_stdin()

    def read_until(mut self, text: String) raises:
        """Reads the output until it holds `text`. Raises when the output
        ends first."""
        var fd = self._sup.stdout_fd()
        while text not in self.out:
            var chunk = self._sup.read_blocking(fd)
            if chunk.eof or chunk.error:
                raise Error("the output ended before '" + text + "': " + self.out)
            self.out += chunk.text

    def interrupt(mut self, bound_ms: Int) -> ExitInfo:
        """Sends SIGINT and waits up to `bound_ms` for the exit, then
        SIGKILL: how it ended."""
        return self._sup.terminate_with(SIGINT, bound_ms, False)

    def signal_interrupt(self) -> Int:
        """Sends SIGINT and returns at once: 0, or a negative errno."""
        return Int(self._sup.signal(SIGINT))

    def finish(mut self) raises -> Ran:
        """Closes the input, reads the rest of the output and the error
        stream, and waits for the exit."""
        self._sup.close_stdin()
        var both = self._sup.drain_both(self._sup.stdout_fd(), self._sup.stderr_fd())
        var info = self._sup.wait_exit()
        self._sup.close()
        return Ran(info, self.out + both[0], both[1])
