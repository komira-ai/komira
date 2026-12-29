# =============================================================================
# oci_runtime/crun.mojo — the argument lists of the `crun` commands.
# =============================================================================
#
# What a caller runs `crun` with, as jobscheduler's Rust driver runs it
# (`crates/js-contain/src/oci/crun.rs`, through the `runc` crate 0.3): the
# global options first (`--root <state folder>`, then `--debug`, then
# `--log <file> --log-format json`), then the command:
#
#   create --bundle <bundle> [--pid-file <file>] <id>     start <id>
#   run --bundle <bundle> [--pid-file <file>] <id>        kill <id> <signal>
#   delete --force <id>                                   state <id>
#
# (`--pid-file` is where `crun` writes the container's pid once it has
# started it: the Rust driver's run of a host lease gives one.)
#
# The lists do not hold the program: the caller runs the `crun` it was
# configured with and passes the list as its arguments. Nothing here starts
# a process, reads a file or the clock.
# =============================================================================

from oci_runtime.error import OciRuntimeError, OciRuntimeErrorKind


def _id_byte(b: UInt8) -> Bool:
    """A letter, a digit, `_`, `+`, `-` or `.`."""
    return (
        (b >= UInt8(ord("a")) and b <= UInt8(ord("z")))
        or (b >= UInt8(ord("A")) and b <= UInt8(ord("Z")))
        or (b >= UInt8(ord("0")) and b <= UInt8(ord("9")))
        or b == UInt8(ord("_"))
        or b == UInt8(ord("+"))
        or b == UInt8(ord("-"))
        or b == UInt8(ord("."))
    )


struct ContainerId(Copyable, Movable, Writable):
    """The id of a container in a `crun` state folder: letters, digits,
    `_`, `+`, `-` and `.`, not starting with `-` (`crun` would read it as an
    option), and not `.` or `..` (a container's state is the folder of its
    id). It writes its text."""

    var _text: String

    def __init__(out self, text: String) raises OciRuntimeError:
        var bytes = text.as_bytes()
        var ok = len(bytes) > 0 and bytes[0] != UInt8(ord("-"))
        ok = ok and text != "." and text != ".."
        for i in range(len(bytes)):
            ok = ok and _id_byte(bytes[i])
        if not ok:
            raise OciRuntimeError(
                OciRuntimeErrorKind.BAD_ID,
                String("'", text, "' is not a container id"),
            )
        self._text = text.copy()

    def text(self) -> String:
        return self._text.copy()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._text)


def _absolute(what: String, path: String) raises OciRuntimeError:
    """Refuses `path` unless it is absolute and holds no NUL byte."""
    var bytes = path.as_bytes()
    var ok = len(bytes) > 0 and bytes[0] == UInt8(ord("/"))
    for i in range(len(bytes)):
        ok = ok and bytes[i] != UInt8(0)
    if not ok:
        raise OciRuntimeError(
            OciRuntimeErrorKind.BAD_PATH,
            String("the ", what, " '", path, "' is not an absolute path"),
        )


struct Crun(Copyable, Movable):
    """The global options of every command of one `crun` state folder: its
    `--root`, and when given, `--debug` and a JSON log (`--log <file>
    --log-format json`)."""

    var _root: String
    var _log: Optional[String]
    var _debug: Bool

    def __init__(
        out self,
        root: String,
        var log: Optional[String] = None,
        debug: Bool = False,
    ) raises OciRuntimeError:
        """Refuses (`BAD_PATH`) a state folder or a log that is not an
        absolute path."""
        _absolute("state folder", root)
        if log:
            _absolute("log", log.value())
        self._root = root.copy()
        self._log = log^
        self._debug = debug

    def _command(self, verb: String) -> List[String]:
        """The global options, then `verb`."""
        var args = List[String]()
        args.append("--root")
        args.append(self._root.copy())
        if self._debug:
            args.append("--debug")
        if self._log:
            args.append("--log")
            args.append(self._log.value().copy())
            args.append("--log-format")
            args.append("json")
        args.append(verb.copy())
        return args^

    def _with_bundle(
        self,
        verb: String,
        id: ContainerId,
        bundle: String,
        pid_file: Optional[String],
    ) raises OciRuntimeError -> List[String]:
        _absolute("bundle", bundle)
        if pid_file:
            _absolute("pid file", pid_file.value())
        var args = self._command(verb)
        args.append("--bundle")
        args.append(bundle.copy())
        if pid_file:
            args.append("--pid-file")
            args.append(pid_file.value().copy())
        args.append(id.text())
        return args^

    def create(
        self,
        id: ContainerId,
        bundle: String,
        var pid_file: Optional[String] = None,
    ) raises OciRuntimeError -> List[String]:
        """`create --bundle <bundle> [--pid-file <file>] <id>`: makes the
        container of the bundle folder `bundle` (its `config.json`), stopped
        before its process runs. Refuses a bundle or a pid file that is not
        an absolute path."""
        return self._with_bundle("create", id, bundle, pid_file)

    def run(
        self,
        id: ContainerId,
        bundle: String,
        var pid_file: Optional[String] = None,
    ) raises OciRuntimeError -> List[String]:
        """`run --bundle <bundle> [--pid-file <file>] <id>`: create, start
        and delete in one `crun`, which exits with the container's exit
        status. Refuses a bundle or a pid file that is not an absolute
        path."""
        return self._with_bundle("run", id, bundle, pid_file)

    def start(self, id: ContainerId) -> List[String]:
        """`start <id>`: runs the process of a created container."""
        var args = self._command("start")
        args.append(id.text())
        return args^

    def kill(self, id: ContainerId, signal: UInt32) -> List[String]:
        """`kill <id> <signal>`: sends signal number `signal` to the
        container's first process (the number as given: `crun` refuses one
        it does not know)."""
        var args = self._command("kill")
        args.append(id.text())
        args.append(String(signal))
        return args^

    def delete(self, id: ContainerId) -> List[String]:
        """`delete --force <id>`: removes the container, killing it first
        when it runs; a container `crun` does not know is no error."""
        var args = self._command("delete")
        args.append("--force")
        args.append(id.text())
        return args^

    def state(self, id: ContainerId) -> List[String]:
        """`state <id>`: prints the container's state as JSON
        (`parse_state` reads it)."""
        var args = self._command("state")
        args.append(id.text())
        return args^
