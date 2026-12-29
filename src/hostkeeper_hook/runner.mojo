# =============================================================================
# hostkeeper_hook/runner.mojo -- how a program is run: the one place a port
# starts one, so a test feeds recorded output instead of touching the
# machine.
# =============================================================================
#
# The package has no runner of the machine's: the hook that uses it gives
# one (the Rust crate's users do the same), and a test gives a fake. An
# environment is a list of `KEY=VALUE` entries, as `supervisor`'s
# `ChildSpec.set_env` takes it.
# =============================================================================


struct RunFailed(Copyable, Movable, Writable):
    """A program that could not be run or did not exit with status 0. The
    text says which program failed and how, never what it printed."""

    var message: String
    """The text."""

    def __init__(out self, var message: String):
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


struct Streams(Copyable, Movable):
    """The last bytes of the two output streams of a program that exited
    with status 0. `Streams()` is empty with nothing dropped."""

    var stdout: List[UInt8]
    """The end of standard output."""
    var stderr: List[UInt8]
    """The end of standard error."""
    var dropped: Bool
    """Whether either stream printed more than was kept."""

    def __init__(out self):
        self.stdout = List[UInt8]()
        self.stderr = List[UInt8]()
        self.dropped = False


trait CommandRunner(Deinitable, Movable):
    """Runs a program and returns what it printed."""

    def run(mut self, program: String, args: List[String]) raises RunFailed -> String:
        """Runs `program` with `args` and returns its standard output when it
        exits with status 0."""
        ...

    def run_in(
        mut self, program: String, args: List[String], env: List[String]
    ) raises RunFailed -> String:
        """Like `run`, but the program's environment is exactly `env`
        (`KEY=VALUE` entries): the environment of the caller is not passed
        on."""
        ...

    def run_streams(
        mut self,
        program: String,
        args: List[String],
        env: List[String],
        keep: Int,
        limit_ms: Int,
    ) raises RunFailed -> Streams:
        """Like `run_in`, but both of the program's output streams are read,
        each kept to its last `keep` bytes: a program that prints more is not
        an error, the older bytes are dropped and `Streams.dropped` says so.
        The call fails when the program has not exited within `limit_ms`. A
        runner that cannot read the second stream raises
        `reads_no_standard_error(program)` and does not guess."""
        ...


def reads_no_standard_error(program: String) -> RunFailed:
    """What `run_streams` of a runner that reads no standard error raises:
    `<program>: this runner reads no standard error`."""
    return RunFailed(program + ": this runner reads no standard error")
