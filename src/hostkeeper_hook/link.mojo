# =============================================================================
# hostkeeper_hook/link.mojo -- the release link: a symbolic link to the
# folder of the release that runs.
# =============================================================================
#
# `Link` is the port; `SystemLink` is the machine's. `swap_link` points the
# link at a new target atomically (a new link beside it, renamed over it, the
# folder synced), `read_link` and `real_path` read it, and `resolved`,
# `leads_to`, `points_at` and `same_dir` say where it leads. Two names of one
# folder are the same folder: on macOS `/var` is a link to `/private/var`,
# and hostkeeper names a staged release by its real path while the link sits
# under `/var`.
# =============================================================================

from hostkeeper_hook._ffi import (
    _enoent,
    _os_error,
    _readlink,
    _realpath,
    _rename,
    _symlink,
    _sync_dir,
    _unlink,
)
from hostkeeper_hook.os_error import OsError
from hostkeeper_hook.ports import PortError


trait Link(Deinitable, Movable):
    """The release link."""

    def target(mut self, link: String) raises PortError -> Optional[String]:
        """Where `link` points; `None` when there is no such link. Raises
        when `link` exists and is not a readable symbolic link."""
        ...

    def relink(mut self, link: String, target: String) raises PortError:
        """Points `link` at `target`, atomically: a reader sees the old
        target or the new one and never neither. Does nothing when the link
        already points there."""
        ...

    def real(mut self, path: String) raises PortError -> Optional[String]:
        """The real path of `path`: absolute, with every symbolic link on the
        way resolved (on macOS `/var/lib/x` is `/private/var/lib/x`); `None`
        when nothing is there. Raises when the path cannot be resolved for
        another reason (a part that is not a folder, a folder that cannot be
        searched)."""
        ...


def _components(path: String) -> List[String]:
    """The parts of `path` as Rust's `Path::components` gives them: empty
    parts (doubled and trailing slashes) and `.` parts are left out, except a
    `.` that begins a relative path."""
    var out = List[String]()
    var first = True
    for piece in path.split("/"):
        var part = String(piece)
        if part == "" or (part == "." and not (first and not path.startswith("/"))):
            first = False
            continue
        first = False
        out.append(part^)
    return out^


def _same_path(a: String, b: String) -> Bool:
    """Whether `a` and `b` are one path as Rust's `Path` compares them: both
    absolute or both relative, with the same parts."""
    if a.startswith("/") != b.startswith("/"):
        return False
    var left = _components(a)
    var right = _components(b)
    if len(left) != len(right):
        return False
    for i in range(len(left)):
        if left[i] != right[i]:
            return False
    return True


def _parent(path: String) -> String:
    """The folder of `path` by name, as Rust's `Path::parent` gives it, else
    `path` itself: its parts but the last (`/` for a name at the root, the
    empty path for a bare name); `path` itself when it has no parent (`/`,
    or the empty path)."""
    var parts = _components(path)
    if len(parts) == 0:
        return path
    var absolute = path.startswith("/")
    var out = String("/") if absolute else String()
    for i in range(len(parts) - 1):
        if i > 0:
            out += "/"
        out += parts[i]
    return out^


def resolved(link: String, target: String) -> String:
    """Where a link at `link` that holds `target` points, by name: an
    absolute target as it is, a relative one from the link's folder, with
    `.` and `..` taken away (nothing is looked up)."""
    return _resolved_in(_parent(link), target)


def _resolved_in(dir: String, target: String) -> String:
    """`target` read from the folder `dir`, by name."""
    var parts = List[String]()
    var start = dir
    if target.startswith("/"):
        start = "/"
    for piece in start.split("/"):
        var part = String(piece)
        if part != "":
            parts.append(part^)
    for piece in target.split("/"):
        var part = String(piece)
        if part == "" or part == ".":
            continue
        if part == "..":
            if len(parts) > 0:
                _ = parts.pop()
            continue
        parts.append(part^)
    var absolute = start.startswith("/")
    var out = String("/") if absolute else String()
    for i in range(len(parts)):
        if i > 0:
            out += "/"
        out += parts[i]
    return out^


def leads_to[L: Link](
    mut port: L, link: String, target: String, dir: String
) raises PortError -> Bool:
    """Whether a link at `link` that holds `target` leads to the folder
    `dir`: a relative target is read from the real path of the link's folder
    (so a `..` climbs out of the folder the kernel would climb out of, not
    out of the link's spelling of it), and the place it names and `dir` are
    one folder (`same_dir`)."""
    var parent = _parent(link)
    var real_parent = port.real(parent)
    var start = real_parent.value() if real_parent else parent
    return same_dir(port, _resolved_in(start, target), dir)


def points_at[L: Link](mut port: L, link: String, dir: String) raises PortError -> Bool:
    """Whether the link at `link` points at the folder `dir`: the place its
    target names (see `leads_to`) and `dir` have the same real path. A
    missing link, or a link or `dir` that leads to nothing, points
    nowhere."""
    var target = port.target(link)
    if not target:
        return False
    return leads_to(port, link, target.value(), dir)


def same_dir[L: Link](mut port: L, a: String, b: String) raises PortError -> Bool:
    """Whether `a` and `b` are one folder: both lead somewhere, and to the
    same real path. `a` is resolved first, and `b` only when `a` leads
    somewhere."""
    var real_a = port.real(a)
    if not real_a:
        return False
    var real_b = port.real(b)
    return Bool(real_b) and real_b.value() == real_a.value()


def real_path(path: String) raises OsError -> Optional[String]:
    """The real path of `path` (`realpath(3)`); `None` when nothing is there,
    or a link on the way leads to nothing. Raises when the path cannot be
    resolved for another reason."""
    var out = String()
    var rc = _realpath(path, out)
    if rc >= 0:
        return out^
    if -rc == _enoent():
        return None
    raise _os_error(rc)


def read_link(link: String) raises OsError -> Optional[String]:
    """The target of `link`, as the link holds it (a relative target stays
    relative); `None` when nothing is at the path. Raises when the path is
    there and is not a symbolic link."""
    var out = String()
    var rc = _readlink(link, out)
    if rc >= 0:
        return out^
    if -rc == _enoent():
        return None
    raise _os_error(rc)


def _ok(rc: Int) raises OsError:
    """Raises the error of a system call that returned `rc` when it failed
    (below 0, the negated errno)."""
    if rc < 0:
        raise _os_error(rc)


def swap_link(link: String, target: String) raises OsError:
    """Points `link` at `target`: a new link beside it
    (`<link>.relink`), renamed over it, and the folder synced. A link that
    already points at `target` (the same path, part by part) is left alone,
    and anything at `link` that is not a link is never replaced. When a step
    fails the link is what it was."""
    var now = read_link(link)
    if now and _same_path(now.value(), target):
        return
    var new = link + ".relink"
    # A leftover of an interrupted swap.
    var removed = _unlink(new)
    if removed < 0 and -Int(removed) != _enoent():
        raise _os_error(Int(removed))
    _ok(Int(_symlink(target, new)))
    _ok(Int(_rename(new, link)))
    # A bare name has the empty path for a parent: its folder is the current
    # one.
    var dir = _parent(link)
    if dir == "":
        dir = "."
    _ok(Int(_sync_dir(dir)))


struct SystemLink(Link, Movable):
    """`Link` on the machine's file system."""

    def __init__(out self):
        pass

    def target(mut self, link: String) raises PortError -> Optional[String]:
        try:
            return read_link(link)
        except why:
            raise PortError.io(why.message)

    def relink(mut self, link: String, target: String) raises PortError:
        try:
            swap_link(link, target)
        except why:
            raise PortError.io(why.message)

    def real(mut self, path: String) raises PortError -> Optional[String]:
        try:
            return real_path(path)
        except why:
            raise PortError.io(why.message)
