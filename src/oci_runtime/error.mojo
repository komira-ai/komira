# =============================================================================
# oci_runtime/error.mojo — why a name, an argument or a state was refused.
# =============================================================================
#
# Every function of the package that fails raises an `OciRuntimeError`: an
# `OciRuntimeErrorKind` that names the rule broken, and a message that names
# the value. Writing a `config.json` never fails: every typed value the
# writer is given has a JSON form.
# =============================================================================


@fieldwise_init
struct OciRuntimeErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """What an `OciRuntimeError` is: one of the values below. It writes its
    name (`UNKNOWN_NAME`, `BAD_STATE`, ...)."""

    var _value: Int

    comptime UNKNOWN_NAME = OciRuntimeErrorKind(0)
    """A name of a vocabulary of the runtime spec (a namespace, an rlimit,
    a capability, a seccomp action, operator or architecture, a device type)
    that the vocabulary does not hold."""
    comptime BAD_ID = OciRuntimeErrorKind(1)
    """A container id `crun` would refuse or read as an option: empty, `.`
    or `..`, starting with `-`, or holding a byte other than a letter, a
    digit, `_`, `+`, `-` or `.`."""
    comptime BAD_PATH = OciRuntimeErrorKind(2)
    """A path given to `crun` (the state folder, the log, a bundle, a pid
    file) that is not absolute, or holds a NUL byte."""
    comptime BAD_STATE = OciRuntimeErrorKind(3)
    """What `crun state` printed is not a JSON object, or has no `pid` that
    is a whole number of 0 or more."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("UNKNOWN_NAME")
        elif self._value == 1:
            writer.write("BAD_ID")
        elif self._value == 2:
            writer.write("BAD_PATH")
        else:
            writer.write("BAD_STATE")


struct OciRuntimeError(Copyable, Movable, Writable):
    """What the package raises. `kind` says why; `message` names the value
    refused. It writes `oci_runtime: <message>`."""

    var kind: OciRuntimeErrorKind
    var message: String

    def __init__(out self, kind: OciRuntimeErrorKind, var message: String):
        self.kind = kind
        self.message = message^

    def write_to(self, mut writer: Some[Writer]):
        writer.write("oci_runtime: ", self.message)
