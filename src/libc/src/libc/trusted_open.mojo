# =============================================================================
# trusted_open.mojo: open a file the host trusts, refusing by name
# =============================================================================
#
# `open_trusted(path, rule)` opens `path` for reading only if it is a
# regular file that `rule.owner` owns and whose permission bits keep
# `rule`: none of `rule.forbidden` set, all of `rule.required` set. The open
# does not follow a symbolic link (O_NOFOLLOW) and does not wait for a
# writer on a FIFO (O_NONBLOCK), and every check is made on the open
# descriptor (fstat), so the file checked is the file the caller reads,
# whatever happens to its name meanwhile.
#
# Each refusal is a `TrustError` whose `refusal` names what was wrong:
# `LINK`, `NOT_REGULAR` (a directory, a FIFO, a device), `OWNER`, `MODE`,
# or `SYSTEM` (the open or the fstat failed for another reason: a missing
# path, a denied one, a path holding a NUL byte, and a socket file, which
# open(2) refuses with ENXIO on Linux and EOPNOTSUPP on macOS), which
# carries the `SysError` in `system`. It writes
# "open_trusted('<path>'): <why>".
#
# The two rules hostkeeper reads files under:
#   - a file only its owner may write: `TrustRule(owner, forbidden=0o022)`;
#   - a secret file of mode exactly 0600 or 0400:
#     `TrustRule(owner, forbidden=0o7177, required=0o400)`.
#
# No C of its own: the open is `at_calls.openat` and the check
# `file_calls.fstat`.
# =============================================================================

from libc.at_calls import OpenFlags, _octal, at_cwd, openat
from libc.file_calls import fstat
from libc.owned_fd import OwnedFd
from libc.path_calls import FileKind, FileStat
from libc.sys_error import Errno, SysError, _check_no_nul, _quoted


struct TrustRule(ImplicitlyCopyable, Movable):
    """What `open_trusted` requires of a file besides being a regular one:
    the owner `owner`, no permission bit of `forbidden` (of `mode & 0o7777`,
    set-user-id, set-group-id and sticky included) and every bit of
    `required`."""

    var owner: UInt32
    var forbidden: Int
    var required: Int

    def __init__(out self, owner: UInt32, forbidden: Int, required: Int = 0):
        self.owner = owner
        self.forbidden = forbidden
        self.required = required


@fieldwise_init
struct TrustRefusal(Equatable, ImplicitlyCopyable):
    """Why `open_trusted` refused a file: `LINK` (the open answered ELOOP: a
    symbolic link as the last component, not followed, or too many links on
    the way), `NOT_REGULAR` (a directory, a FIFO or a device), `OWNER`
    (another owner than the rule's), `MODE` (a forbidden bit set or a
    required one clear), `SYSTEM` (the open or the fstat failed for another
    reason, a socket file included; `TrustError.system` holds it)."""

    var _kind: Int32

    comptime LINK = TrustRefusal(1)
    comptime NOT_REGULAR = TrustRefusal(2)
    comptime OWNER = TrustRefusal(3)
    comptime MODE = TrustRefusal(4)
    comptime SYSTEM = TrustRefusal(5)

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind


struct TrustError(Copyable, Movable, Writable):
    """A file `open_trusted` refused. `refusal` names why; `why` says it in
    words (for `SYSTEM`, the whole text of the failed call); `system` holds
    the failed call for `LINK` (ELOOP) and `SYSTEM`, and is `None`
    otherwise. It writes "open_trusted('<path>'): <why>", or for `SYSTEM`
    the failed call: "open_trusted('<path>'): ENOENT (errno 2)"."""

    var refusal: TrustRefusal
    var path: String
    var why: String
    var system: Optional[SysError]

    def __init__(
        out self,
        refusal: TrustRefusal,
        var path: String,
        var why: String,
        var system: Optional[SysError] = None,
    ):
        self.refusal = refusal
        self.path = path^
        self.why = why^
        self.system = system^

    def write_to(self, mut writer: Some[Writer]):
        if self.refusal == TrustRefusal.SYSTEM:
            writer.write(self.why)
            return
        writer.write("open_trusted(", _quoted(self.path), "): ", self.why)


def _call(path: String) -> String:
    return "open_trusted(" + _quoted(path) + ")"


def _system(path: String, var failed: SysError) -> TrustError:
    """A `SYSTEM` refusal of `path` that carries `failed`."""
    var text = String(failed)
    return TrustError(TrustRefusal.SYSTEM, path, text^, failed^)


def _judge(
    path: String, facts: FileStat, rule: TrustRule
) -> Optional[TrustError]:
    """The refusal of `facts`, the fstat of the open `path`, or `None` when
    it is a regular file that keeps `rule`: in that order, the kind, the
    owner, the mode."""
    if facts.kind != FileKind.REGULAR:
        var what = String("a FIFO or a device")
        if facts.kind == FileKind.DIRECTORY:
            what = String("a directory")
        return TrustError(
            TrustRefusal.NOT_REGULAR, path, "not a regular file (" + what + ")"
        )
    if facts.uid != rule.owner:
        return TrustError(
            TrustRefusal.OWNER,
            path,
            "owned by uid " + String(Int(facts.uid)) + ", not uid "
            + String(Int(rule.owner)),
        )
    var set_forbidden = facts.mode & rule.forbidden
    if set_forbidden != 0:
        return TrustError(
            TrustRefusal.MODE,
            path,
            "mode 0o" + _octal(facts.mode) + " has bits 0o"
            + _octal(set_forbidden) + " the rule forbids",
        )
    var missing = rule.required & ~facts.mode
    if missing != 0:
        return TrustError(
            TrustRefusal.MODE,
            path,
            "mode 0o" + _octal(facts.mode) + " lacks bits 0o" + _octal(missing)
            + " the rule requires",
        )
    return None


def open_trusted(path: String, rule: TrustRule) raises TrustError -> OwnedFd:
    """Open `path` for reading if it is a regular file that keeps `rule`
    (`TrustRule`): a symbolic link in its last component is refused, not
    followed, a FIFO is refused without waiting for a writer, and the kind,
    the owner and the mode are read from the open descriptor. The descriptor
    is close-on-exec and non-blocking (which a regular file's reads ignore).

    Raises a `TrustError` naming the refusal: `LINK`, `NOT_REGULAR`, `OWNER`,
    `MODE`, or `SYSTEM` with the errno (ENOENT for a missing path, EACCES,
    EINVAL for a path holding a NUL byte).
    """
    try:
        _check_no_nul("open_trusted", "the path", path)
    except e:
        raise _system(path, e.copy())
    var fd: OwnedFd
    var refusal: Optional[TrustError]
    try:
        fd = openat(
            at_cwd(),
            path,
            OpenFlags.READ_ONLY | OpenFlags.NO_FOLLOW | OpenFlags.NONBLOCK,
        )
        refusal = _judge(path, fstat(fd.raw()), rule)
    except e:
        var named = SysError(_call(path), e.code)
        if e.errno == Errno.ELOOP:
            raise TrustError(
                TrustRefusal.LINK, path, "a symbolic link, not followed", named^
            )
        raise _system(path, named^)
    if refusal:
        raise refusal.take()
    return fd^
