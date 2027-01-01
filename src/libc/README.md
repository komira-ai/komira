# libc

The libc and POSIX layer every package shares: one getenv, the access probes and pthread_self, file and memory-map syscall wrappers with the C shim symbols they call, chunked large writes, RAII file descriptor, Unix sockets with descriptor passing, pipes and splice, the *at calls and openat2, ids, limits, signals and execv, namespaces and the mount API, the XFS project quota, the trusted open, extended attribute sizes, and ioctl with attached buffers.

`getenv` is declared here and nowhere else, so a program never links two
conflicting declarations of it, and the `komira_*` C shim symbols are defined
only in this package's C files. The package root re-exports nothing; import
each name from its module:

- `libc.posix_io`: `RawWriteFd`, an owning handle for a write-only file
  descriptor (`open_truncate`, `open_existing_append`,
  `open_create_exclusive`; `write_bytes`, `pwrite_at`, `writev_addr_len`,
  `seek_to_end`, `ftruncate_size`, `fsync`, `close`, and `raw`, which lends
  the descriptor; it closes itself when dropped), and the path helpers `fsync_path`, `fsync_dir` and
  `prefetch_file_into_page_cache`. `write_bytes`, `pwrite_at` and
  `writev_addr_len` raise a `SysError`.
- `libc.fd_write_all`: `write_all_fd`, which writes a whole byte span to
  a descriptor, at most `max_call_bytes` (64 MiB by default) per `write(2)`,
  and raises a `SysError` rather than return after a partial write.
- `libc.file_calls`: on a descriptor: `fstat` (`FileStat`), `fchown`,
  `fchmod` and `fstatfs`; `statfs` of a path. Both answer `FsType`, the
  file system's type number and whether it is a tmpfs.
- `libc.mount_calls`: the mount API: `open_tree_clone`, a detached copy of
  the tree below a directory, `mount_setattr` (`MountAttrs`: read-only,
  no-exec; always no-suid, no-dev and private) and `move_mount`, which
  attaches it. Linux only; macOS answers ENOSYS.
- `libc.namespaces`: `unshare` and `setns` of a `Namespace` (`NET`,
  `MOUNT`), and `bind_in_netns`, TCP listeners on 127.0.0.1 made inside a
  network namespace by a thread of their own, so the caller never leaves its
  namespace (`NsListeners`). Linux only.
- `libc.chunked_write`: `write_chunked` and `write_chunked_string`,
  which write to a standard-library `FileHandle` in 64 MiB pieces.
- `libc.owned_fd`: `OwnedFd`, which closes a descriptor it owns when
  dropped.
- `libc.anonymous_map`: `AnonymousMap`, one anonymous, private,
  read-write mapping (mmap with `MAP_ANON`), zero when made and unmapped when
  dropped; `bytes()` is a `Span` that lives no longer than the map, and
  `AnonymousMap.mapped_bytes()` is the total of the maps alive now.
- `libc.at_calls`: the calls on a name in a directory open as a
  descriptor (`at_cwd()` for the current one): `openat` (`OpenFlags`, with
  `NO_FOLLOW`, which refuses a symbolic link as the last name, and
  `DIRECTORY`; every descriptor is close-on-exec), `openat2` with
  `Resolve.BENEATH`, which refuses `..` above the directory, an absolute
  path and a link that leads out (EXDEV), or `Resolve.IN_ROOT`, which reads
  the directory as `/`; `mkdirat`, which answers `MkdirAnswer.EXISTS` for a
  name that is taken, `unlinkat`, `renameat`, `symlinkat`, `fstatat` (`None`
  for a missing name; no link is followed), `fchownat` and `fchmodat`.
- `libc.trusted_open`: `open_trusted`, which opens a file for reading
  only if it is a regular file whose owner and permission bits keep a
  `TrustRule` (an owner, the bits it forbids, the bits it requires): a
  symbolic link is refused, not followed, a FIFO is refused without waiting
  for a writer, and the checks are made on the open descriptor. Each
  refusal is a `TrustError` whose `TrustRefusal` names it (`LINK`,
  `NOT_REGULAR`, `OWNER`, `MODE`, or `SYSTEM` with the `SysError`).
- `libc.xattr_calls`: `getxattr_size`, the size of an extended attribute
  of a path, a link asked itself and not followed; `None` when the file
  does not carry it.
- `libc.ioctl_calls`: `ioctl` with an `IoctlArg`: a byte block whose
  address the request takes, and up to `IOCTL_MAX_ATTACHED` attached
  buffers whose addresses are written into the block for the call (a
  request whose argument points to other buffers, such as the Linux IPMI
  device's). A block smaller than the size the request number encodes is
  refused before the call. Request numbers come from the platform's
  headers: `IoctlRequest` (`FIONREAD`, `TIOCGWINSZ`, `SIOCETHTOOL`) and
  `ioctl_request`, which encodes an `IoctlDirection`, a group, a number and
  a size as C's `_IOR` and its kin do.
- `libc.dir_walk`: `list_dir`, the entries of one directory in byte
  order of their names, and `walk_dir`, every entry below a root by relative
  path, bottom-up; each `DirEntry` carries the `lstat` facts, and no symbolic
  link is followed.
- `libc.fd_calls`: on a descriptor any owner lends (`OwnedFd.raw()`,
  `RawWriteFd.raw()`): `fdatasync`, `fallocate_keep_size`, `punch_hole`,
  and `flock_try`, which answers `FlockAnswer.HELD` when another open file
  holds the lock, and `flock_unlock`. `close_on_exec` reads whether a
  program the process starts with exec inherits the descriptor
  (FD_CLOEXEC).
- `libc.path_calls`: `statvfs` (`FsUsage`), `link_create_only`, which
  answers `LinkAnswer.EXISTS` when the new name is taken and never replaces
  it, `lstat` (`FileStat`, `FileKind`; `None` only for a missing path) and
  `readlink`.
- `libc.unix_socket`: AF_UNIX sockets: `unix_socketpair` (a `SocketPair`
  of `SocketKind.STREAM` or `SocketKind.DATAGRAM`), `unix_listen`,
  `unix_accept` and `unix_connect` on a socket file, and `send_frame` and
  `recv_frame`, which send and receive one frame with at most one
  descriptor riding along (SCM_RIGHTS; a `ReceivedFrame` holds the byte
  count and the descriptor, if one came). Every socket is close-on-exec,
  and a send to a closed peer fails with EPIPE rather than raising
  SIGPIPE.
- `libc.xfs_quota`: the XFS project quota: `fs_get_xattr` and
  `fs_set_xattr`, a directory's project id and inherit flag (`FsxAttr`,
  FS_IOC_FSGETXATTR and FS_IOC_FSSETXATTR), and on the block device
  `xfs_quota_state` (`ProjectQuotaState`), `xfs_get_quota`
  (`ProjectQuota`) and `xfs_set_limits` (quotactl). Linux only.
- `libc.pipe`: `make_pipe` (a close-on-exec `Pipe`), `pipe_capacity` and
  `set_pipe_capacity` (F_GETPIPE_SZ, F_SETPIPE_SZ), and `splice`, which
  moves bytes between a pipe and another descriptor in the kernel. The
  capacity calls and `splice` are Linux system calls; on macOS they raise
  ENOSYS.
- `libc.errno_text`: `errno_text`, the `<strerror text> (errno N)` form in
  which `libc.unix_socket` and `libc.pipe` name a failed system call; and
  the private `<NAME> (errno N)` form ("ENOENT (errno 2)") of the errors of
  `fd_calls`, `path_calls`, `dir_walk` and `anonymous_map`, and of every
  `SysError`.
- `libc.posix`: the one `getenv` (`_read_env`, and `_read_env_into`
  for secrets), the one `unsetenv` (`_unset_env`, which removes a secret's
  variable once it is read), the `access(2)` probes `_path_is_directory` and
  `_path_is_executable`, and `_thread_self`.
- `libc.process_calls`: `geteuid`, `getegid`, `setuid`, `setgid` and
  `setgroups` (for the calling thread only), `setrlimit` of a `Resource`,
  `getpriority` and `setpriority` (the calling thread's nice), `kill` and
  `kill_group` with a `Signal` (a pid below 1, and a group below 2, is
  refused), and `execv`. The
  id and priority setters are Linux's; macOS answers ENOSYS.
- `libc.sys_error`: `SysError`, the error `at_calls`, `file_calls`,
  `ioctl_calls`, `mount_calls`, `namespaces`, `process_calls`,
  `xattr_calls` and `xfs_quota` raise (and `trusted_open` carries; of
  `fd_calls`, `close_on_exec` raises one too): the call with its arguments, the errno, and its `Errno` kind, the
  same on every platform, which a caller branches on
  (`e.errno == Errno.ELOOP`). The writes of `fd_write_all` and `posix_io`
  raise it too, so a caller tells a full disk (`Errno.ENOSPC`) or quota
  (`Errno.EDQUOT`) from any other failed write.
- `libc.udp_socket`: IPv4 UDP sockets: `udp_bind` binds one to a
  `UdpEndpoint` (an `Ipv4Address` and a port; a named port is shared with
  SO_REUSEADDR, port 0 takes a port no other socket shares), with
  `broadcast` (SO_BROADCAST) and to one `interface` (SO_BINDTODEVICE, Linux
  only; macOS answers ENOSYS); `udp_send_to` sends one datagram,
  `udp_recv_from` receives one and names its sender (`ReceivedDatagram`),
  and `udp_local` says where a socket is bound. The socket is blocking;
  async_rt's `UdpSocket` parks it on a reactor. Each call raises a
  `SysError`.
- `libc.unix_datagram`: `unix_datagram_send`, one datagram to the AF_UNIX
  datagram socket at a `UnixAddress` (a path, or on Linux an abstract name),
  sent without waiting, as a service sends systemd `READY=1`: a full queue
  answers EAGAIN, a missing path ENOENT; and `unix_datagram_bind`, the
  socket that receives such datagrams. Each call raises a `SysError`.
- The C shim (`native/komira_libc_posix.c`) holds the fixed-arity wrappers
  over the variadic and platform-width POSIX calls, including the read-only
  memory-map, `munmap` and `madvise` wrappers `byte_buffer` calls, and the
  socket, pipe and splice wrappers, which return `-errno` on failure.
  `komira_libc_write`, `komira_libc_pwrite` and `komira_libc_writev`, the
  writes of `fd_write_all` and `posix_io`, return `-errno` too.
  `native/komira_libc_at.c` holds the wrappers of `at_calls`,
  `file_calls`, `ioctl_calls` and `xattr_calls` and the errno names and
  kinds; `native/komira_libc_datagram.c` those of `udp_socket` and
  `unix_datagram`; `native/komira_libc_host.c`
  those of `mount_calls`, `namespaces`, `process_calls` and `xfs_quota`. Every platform constant (flags, resolve scopes, signals,
  limits, errno kinds) is mapped there from this package's own numbers.

The calls of `anonymous_map`, `dir_walk`, `fd_calls` (but `close_on_exec`,
which raises a `SysError`) and `path_calls` read errno in C right after the
failing call, make a call a signal interrupted again, and raise with the
call, its arguments and the errno's name:
`lstat('/a/b'): EACCES (errno 13)`. An answer a caller acts on is a value,
not an error: a lock another file holds, a name that is taken, a path that
is missing. Text from the kernel (a link's target, a name in a directory)
becomes a `String` only when it is UTF-8, and is refused by name otherwise.
The modules that raise `SysError` do the same, and a path or a name holding a
NUL byte is refused (EINVAL) before any call.

## Examples

Write a file through a raw descriptor in a temporary directory, which the
example removes even if a step fails: a positional write leaves the
descriptor's offset alone, a second descriptor opened to append starts at the
end, and an exclusive create of an existing path is refused:

```mojo module
from std.testing import assert_equal, assert_true
from std.os import remove, rmdir
from std.os.path import exists
from std.tempfile import mkdtemp
from libc.chunked_write import write_chunked_string
from libc.posix_io import RawWriteFd, fsync_dir, fsync_path


def main() raises:
    var dir = mkdtemp()
    var path = dir + "/data.txt"
    var notes = dir + "/notes.txt"
    try:
        var fd = RawWriteFd.open_truncate(path)
        fd.write_bytes("hello, world".as_bytes())
        fd.pwrite_at(7, "WORLD".as_bytes())  # the offset stays at 12
        fd.write_bytes("!".as_bytes())
        fd.close()
        fd.close()  # closing twice is a no-op
        assert_true(fd.is_closed())

        var appender = RawWriteFd.open_existing_append(path)
        assert_equal(appender.seek_to_end(), 13)  # the file's size
        appender.write_bytes(" bye".as_bytes())
        appender.ftruncate_size(15)  # cut back to 15 bytes
        appender.close()
        fsync_path(path)
        fsync_dir(dir)
        with open(path, "r") as f:
            assert_equal(f.read(), "hello, WORLD! b")

        var refused = False
        try:
            _ = RawWriteFd.open_create_exclusive(path)
        except:
            refused = True
        assert_true(refused)

        with open(notes, "w") as handle:
            write_chunked_string(handle, "one write, at most 64 MiB a piece")
        with open(notes, "r") as f:
            assert_equal(f.read(), "one write, at most 64 MiB a piece")
    finally:
        if exists(path):
            remove(path)
        if exists(notes):
            remove(notes)
        rmdir(dir)
```

Lock a file, give a file a second name only where the name is free, punch a
hole that reads back as zeros, walk a tree bottom-up, and use memory no
allocator hands out:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.os import mkdir, remove, rmdir
from std.tempfile import mkdtemp
from libc.anonymous_map import AnonymousMap
from libc.dir_walk import list_dir, walk_dir
from libc.fd_calls import (
    FlockAnswer, FlockMode, fallocate_keep_size, fdatasync, flock_try,
    flock_unlock, punch_hole,
)
from libc.path_calls import (
    FileKind, LinkAnswer, link_create_only, lstat, readlink, statvfs,
)
from libc.posix_io import RawWriteFd


def main() raises:
    var dir = mkdtemp()
    var cells = dir + "/cells"
    var lock_path = dir + "/node.lock"
    try:
        var fd = RawWriteFd.open_truncate(cells)
        var data = List[UInt8](length=3 * 4096, fill=UInt8(1))
        fd.write_bytes(Span(data))
        punch_hole(fd.raw(), 4096, 4096)  # the middle block reads zeros
        fallocate_keep_size(fd.raw(), 0, 1 << 20)  # the size stays 12288
        fdatasync(fd.raw())
        fd.close()
        with open(cells, "r") as f:
            var back = f.read_bytes()
            assert_equal(len(back), 3 * 4096)
            assert_equal(Int(back[4096]), 0)
            assert_equal(Int(back[0]), 1)

        var first = RawWriteFd.open_truncate(lock_path)
        var second = RawWriteFd.open_existing_append(lock_path)
        assert_true(flock_try(first.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.TAKEN)
        assert_true(flock_try(second.raw(), FlockMode.EXCLUSIVE) == FlockAnswer.HELD)
        flock_unlock(first.raw())
        first.close()
        second.close()

        assert_true(link_create_only(cells, dir + "/blob") == LinkAnswer.LINKED)
        assert_true(link_create_only(lock_path, dir + "/blob") == LinkAnswer.EXISTS)
        assert_equal(lstat(dir + "/blob").value().link_count, 2)
        assert_false(Bool(lstat(dir + "/absent")))
        assert_true(statvfs(dir).total_bytes > 0)

        mkdir(dir + "/sub")
        var entries = walk_dir(dir)  # the entries of sub before sub itself
        assert_equal(entries[0].path, "blob")
        assert_true(entries[3].stat.kind == FileKind.DIRECTORY)
        assert_equal(len(list_dir(dir + "/sub")), 0)
        rmdir(dir + "/sub")

        var arena = AnonymousMap(4096)
        var bytes = arena.bytes()
        bytes[0] = UInt8(9)
        assert_true(AnonymousMap.mapped_bytes() >= 4096)  # until `arena` drops
        assert_equal(Int(arena.bytes()[1]), 0)  # the rest is zero

        var not_a_link = String()
        try:
            _ = readlink(cells)  # the target of a symbolic link, as stored
        except e:
            not_a_link = String(e)
        assert_true(not_a_link.endswith("EINVAL (errno 22)"))
    finally:
        if lstat(cells):
            remove(cells)
        if lstat(dir + "/blob"):
            remove(dir + "/blob")
        if lstat(lock_path):
            remove(lock_path)
        rmdir(dir)
```

`write_all_fd` issues no system call for an empty span, refuses a clamp that
cannot make progress (EINVAL), and raises a `SysError` that names the caller's
context and the errno of the failed write. `OwnedFd` treats a negative
descriptor as nothing to close:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from libc.fd_write_all import write_all_fd
from libc.owned_fd import OwnedFd
from libc.sys_error import Errno


def main() raises:
    var nothing = OwnedFd(Int32(-1))
    assert_false(nothing.is_valid())
    assert_equal(write_all_fd(nothing.raw(), "".as_bytes(), "demo"), 0)

    var clamp_error = String()
    try:
        _ = write_all_fd(nothing.raw(), "data".as_bytes(), "demo", max_call_bytes=0)
    except e:
        clamp_error = String(e)
    assert_true(clamp_error.startswith("demo: write_all_fd was given max_call_bytes=0"))

    var write_error = String()
    var write_errno = Errno.OTHER
    try:
        _ = write_all_fd(nothing.raw(), "data".as_bytes(), "demo")
    except e:
        write_error = String(e)
        write_errno = e.errno
    assert_true(write_error.startswith("demo: write(2) returned -1 for a 4-byte call"))
    assert_true(write_error.endswith(": EBADF (errno 9)"))
    assert_true(write_errno == Errno.EBADF)
```

Send a descriptor over a socket pair: the receiver gets a descriptor of its
own for the same open file, and a frame sent with no descriptor gets none.
On Linux, `splice` moves the file's bytes through a pipe into a socket
without copying them through the program's memory. A listener on a socket
file takes a connection; socket addresses hold short paths (at most 107
bytes on Linux, 103 on macOS), so the example names its socket relative to
the directory it enters:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.os import chdir, remove, rmdir
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from libc.fd_calls import close_on_exec
from libc.pipe import make_pipe, pipe_capacity, set_pipe_capacity, splice
from libc.unix_socket import (
    SocketKind,
    recv_frame,
    send_frame,
    unix_accept,
    unix_connect,
    unix_listen,
    unix_socketpair,
)


def main() raises:
    var home = String(cwd())
    var dir = mkdtemp()
    var path = dir + "/data.txt"
    with open(path, "w") as f:
        f.write("hello, world")
    chdir(dir)
    try:
        var file = open(path, "r")
        var fd = RawFileDescriptor(file)._raw()
        var pair = unix_socketpair()
        assert_true(close_on_exec(pair.first.raw()))  # no child inherits it
        var tag = List[UInt8]("F".as_bytes())
        _ = send_frame(pair.first.raw(), Span(tag), Optional(fd))
        _ = send_frame(pair.first.raw(), Span(tag))

        var buf = List[UInt8](length=1, fill=0)
        var frame = recv_frame(pair.second.raw(), Span(buf))
        assert_equal(frame.byte_count, 1)
        var received = frame.descriptor.take()  # a new descriptor, same file
        var text = List[UInt8](length=5, fill=0)
        var reader = RawFileDescriptor(received.raw())
        _ = reader.read_bytes(Span(text))
        assert_equal(String(StringSlice(unsafe_from_utf8=Span(text))), "hello")
        _ = received^
        assert_false(Bool(recv_frame(pair.second.raw(), Span(buf)).descriptor))

        var dgram = unix_socketpair(SocketKind.DATAGRAM)
        _ = send_frame(dgram.first.raw(), Span(tag))
        assert_equal(recv_frame(dgram.second.raw(), Span(text)).byte_count, 1)
        _ = dgram^

        comptime if CompilationTarget.is_linux():
            var pipe = make_pipe()
            assert_equal(set_pipe_capacity(pipe.write_end.raw(), 1 << 20), 1 << 20)
            assert_equal(pipe_capacity(pipe.read_end.raw()), 1 << 20)
            # Bytes 7 to 11 of the file, read at an offset, into the pipe, then
            # from the pipe into the socket.
            assert_equal(splice(fd, Optional(7), pipe.write_end.raw(), None, 5), 5)
            assert_equal(splice(pipe.read_end.raw(), None, pair.first.raw(), None, 5), 5)
            assert_equal(recv_frame(pair.second.raw(), Span(text)).byte_count, 5)
            assert_equal(String(StringSlice(unsafe_from_utf8=Span(text))), "world")
            _ = pipe^

        var listener = unix_listen("s.sock")
        var client = unix_connect("s.sock")
        var server = unix_accept(listener.raw())
        assert_true(close_on_exec(server.raw()))
        _ = send_frame(client.raw(), Span(tag))
        assert_equal(recv_frame(server.raw(), Span(buf)).byte_count, 1)
        # A value lives until its last use, and `.raw()` hands out a plain
        # number: keep each owner until the last call that takes its descriptor.
        _ = listener^
        _ = client^
        _ = server^
        _ = pair^
        _ = file^
    finally:
        if exists(dir + "/s.sock"):
            remove(dir + "/s.sock")
        chdir(home)
        remove(path)
        rmdir(dir)
```

Open names in a directory the way a container's file system is set up:
`openat` with `NO_FOLLOW` refuses a symbolic link, `mkdirat` over a name that
is taken answers `EXISTS`, and on Linux `openat2` beneath the directory
refuses a `..` that climbs above it:

```mojo module
from std.testing import assert_true
from std.os import remove, rmdir
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from libc.at_calls import (
    MkdirAnswer,
    OpenFlags,
    Resolve,
    at_cwd,
    mkdirat,
    openat,
    openat2,
    symlinkat,
)
from libc.path_calls import lstat
from libc.sys_error import Errno


def main() raises:
    var dir = mkdtemp()
    try:
        with open(dir + "/real", "w") as f:
            f.write("data")
        var at = openat(at_cwd(), dir, OpenFlags.DIRECTORY | OpenFlags.NO_FOLLOW)
        symlinkat("real", at.raw(), "link")

        var refused = Errno.OTHER
        try:
            var fd = openat(at.raw(), "link", OpenFlags.NO_FOLLOW)
            _ = fd^
        except e:
            refused = e.errno
        assert_true(refused == Errno.ELOOP)

        assert_true(mkdirat(at.raw(), "sub", 0o755) == MkdirAnswer.MADE)
        assert_true(mkdirat(at.raw(), "sub", 0o755) == MkdirAnswer.EXISTS)

        comptime if CompilationTarget.is_linux():
            var escaped = Errno.OTHER
            try:
                var up = openat2(
                    at.raw(), "sub/../..", OpenFlags.DIRECTORY, Resolve.BENEATH
                )
                _ = up^
            except e:
                escaped = e.errno
            assert_true(escaped == Errno.EXDEV)
        _ = at^
    finally:
        for name in ["link", "real"]:
            if lstat(dir + "/" + name):
                remove(dir + "/" + name)
        if lstat(dir + "/sub"):
            rmdir(dir + "/sub")
        rmdir(dir)
```

The other `*at` calls work on names under an open directory: `fstatat`
reports a name (`None` when there is none), `fchmodat` and `fchownat` set
its bits and owner, `renameat` replaces a target, and `unlinkat` removes a
file or, with `directory` set, an empty directory:

```mojo module
from std.testing import assert_equal, assert_false
from std.os import rmdir
from std.tempfile import mkdtemp
from libc.at_calls import (
    OpenFlags,
    at_cwd,
    fchmodat,
    fchownat,
    fstatat,
    mkdirat,
    openat,
    renameat,
    unlinkat,
)


def main() raises:
    var dir = mkdtemp()
    var at = openat(at_cwd(), dir, OpenFlags.DIRECTORY | OpenFlags.NO_FOLLOW)
    try:
        with open(dir + "/a", "w") as f:
            f.write("new")
        with open(dir + "/b", "w") as f:
            f.write("old")
        var st = fstatat(at.raw(), "a").value()
        fchmodat(at.raw(), "a", 0o600)
        fchownat(at.raw(), "a", st.uid, st.gid)
        assert_equal(fstatat(at.raw(), "a").value().mode, 0o600)

        renameat(at.raw(), "a", at.raw(), "b")
        assert_false(Bool(fstatat(at.raw(), "a")))
        assert_equal(fstatat(at.raw(), "b").value().size, 3)

        _ = mkdirat(at.raw(), "sub", 0o755)
        unlinkat(at.raw(), "b", False)
        unlinkat(at.raw(), "sub", True)
        assert_false(Bool(fstatat(at.raw(), "sub")))
    finally:
        _ = at^
        rmdir(dir)
```

Read and set a file through its descriptor: `fstat` reports what the
descriptor holds (its owner included), `fchmod` sets the bits whatever the
umask, `fchown` to the file's own ids is allowed, and `statfs` of the path
and `fstatfs` of the descriptor name the same file system:

```mojo module
from std.testing import assert_equal, assert_true
from std.os import remove, rmdir
from std.tempfile import mkdtemp
from libc.at_calls import OpenFlags, at_cwd, openat
from libc.file_calls import fchmod, fchown, fstat, fstatfs, statfs
from libc.path_calls import FileKind
from libc.process_calls import geteuid


def main() raises:
    var dir = mkdtemp()
    try:
        with open(dir + "/f", "w") as f:
            f.write("hello")
        var fd = openat(at_cwd(), dir + "/f", OpenFlags.READ_ONLY)
        var st = fstat(fd.raw())
        assert_true(st.kind == FileKind.REGULAR)
        assert_equal(st.size, 5)
        assert_equal(Int(st.uid), Int(geteuid()))

        fchmod(fd.raw(), 0o640)
        assert_equal(fstat(fd.raw()).mode, 0o640)
        fchown(fd.raw(), st.uid, st.gid)

        assert_true(statfs(dir + "/f") == fstatfs(fd.raw()))
        _ = fd^
    finally:
        remove(dir + "/f")
        rmdir(dir)
```

Process calls refuse what would reach further than asked: `kill` of a pid
below 1 (which kill(2) reads as the caller's group, or every process) is
refused before any call, a signal to no process answers `ESRCH`, and a soft
limit above its hard limit answers `EINVAL`:

```mojo module
from std.testing import assert_true
from libc.process_calls import Resource, Signal, kill, setrlimit
from libc.sys_error import Errno


def main() raises:
    var below_one = Errno.OTHER
    try:
        kill(Int32(0), Signal.TERM)
    except e:
        below_one = e.errno
    assert_true(below_one == Errno.EINVAL)

    var nobody = Errno.OTHER
    try:
        kill(Int32(2147483646), Signal.TERM)
    except e:
        nobody = e.errno
    assert_true(nobody == Errno.ESRCH)

    var inverted = Errno.OTHER
    try:
        setrlimit(Resource.FILE_SIZE, UInt64(2), UInt64(1))
    except e:
        inverted = e.errno
    assert_true(inverted == Errno.EINVAL)
```

On Linux the namespace, mount and quota calls refuse what is not theirs: a
plain file is no namespace for `setns` or `bind_in_netns` (`EINVAL`, or
`EPERM` where a seccomp filter withholds `setns`; the error of
`bind_in_netns` names its `setns` step), a mount point or a device holding a
NUL byte is refused before any call, and a pipe has no project attributes
(`ENOTTY`). The calls that need `CAP_SYS_ADMIN` (`unshare`,
`open_tree_clone`, `mount_setattr`, `move_mount`, the quota calls on an XFS
device) are exercised by `//src/libc:libc_kernel_integration`:

```mojo module
from std.testing import assert_true
from std.os import remove, rmdir
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from libc.at_calls import OpenFlags, at_cwd, openat
from libc.mount_calls import move_mount
from libc.namespaces import Namespace, bind_in_netns, setns
from libc.pipe import make_pipe
from libc.sys_error import Errno
from libc.xfs_quota import fs_get_xattr, xfs_quota_state


def main() raises:
    comptime if CompilationTarget.is_linux():
        var dir = mkdtemp()
        try:
            with open(dir + "/plain", "w") as f:
                f.write("no namespace")
            var file = openat(at_cwd(), dir + "/plain", OpenFlags.READ_ONLY)

            var joined = Errno.OTHER
            try:
                setns(file.raw(), Namespace.NET)
            except e:
                joined = e.errno
            assert_true(joined == Errno.EINVAL or joined == Errno.EPERM)

            var ports: List[UInt16] = [0]
            var step = String()
            try:
                var made = bind_in_netns(file.raw(), Span(ports))
                _ = made^
            except e:
                step = String(e)
            assert_true(step.find("): setns: E").or_else(-1) >= 0)
            _ = file^

            var nul = Errno.OTHER
            try:
                move_mount(Int32(-1), "/a" + chr(0) + "b")
            except e:
                nul = e.errno
            assert_true(nul == Errno.EINVAL)

            var device = Errno.OTHER
            try:
                _ = xfs_quota_state("/dev/a" + chr(0))
            except e:
                device = e.errno
            assert_true(device == Errno.EINVAL)

            var p = make_pipe()
            var attrs = Errno.OTHER
            try:
                _ = fs_get_xattr(p.read_end.raw())
            except e:
                attrs = e.errno
            assert_true(attrs == Errno.ENOTTY)
            _ = p^
        finally:
            remove(dir + "/plain")
            rmdir(dir)
```

A file the host trusts is opened with `open_trusted`: here a file only its
owner may write. A symbolic link to it is refused by name, not followed;
the file itself opens. A fresh file carries no extended attribute.
`ioctl` with FIONREAD writes the count of bytes waiting in a pipe into its
block, and a block can carry the address of an attached buffer, which
`attach` refuses to place over another:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from std.os import remove, rmdir
from std.os.path import exists
from std.tempfile import mkdtemp
from libc.at_calls import at_cwd, fchmodat, symlinkat
from libc.fd_write_all import write_all_fd
from libc.ioctl_calls import (
    IoctlArg,
    IoctlDirection,
    IoctlRequest,
    ioctl,
    ioctl_request,
)
from libc.pipe import make_pipe
from libc.process_calls import geteuid
from libc.trusted_open import TrustRefusal, TrustRule, open_trusted
from libc.xattr_calls import getxattr_size


def main() raises:
    var dir = mkdtemp()
    var path = dir + "/hostkeeper.toml"
    var link = dir + "/link"
    try:
        with open(path, "w") as f:
            f.write("trusted")
        fchmodat(at_cwd(), path, 0o644)  # whatever the umask gave it
        var rule = TrustRule(owner=geteuid(), forbidden=0o022)
        var fd = open_trusted(path, rule)
        _ = fd^

        symlinkat(path, at_cwd(), link)
        var refused = TrustRefusal.SYSTEM
        try:
            _ = open_trusted(link, rule)
        except e:
            refused = e.refusal
        assert_true(refused == TrustRefusal.LINK)

        var size = Optional[Int](0)
        try:
            size = getxattr_size(path, "user.komira-example")
        except e:
            size = None  # a file system that keeps no attributes: ENOTSUP
        assert_false(Bool(size))

        var p = make_pipe()
        var hello = List[UInt8]()
        for b in "hello".as_bytes():
            hello.append(b)
        _ = write_all_fd(p.write_end.raw(), Span(hello), "pipe")
        var count = IoctlArg(List[UInt8](length=4, fill=UInt8(0)))
        _ = ioctl(p.read_end.raw(), IoctlRequest.FIONREAD.number(), count)
        _ = p^
        assert_equal(Int(count.block[0]), 5)

        # A block whose first 8 bytes are to hold the address of a buffer, as
        # an `ipmi_req` holds its message data; the request it would go with
        # is built from the platform's macros.
        var request = IoctlArg(List[UInt8](length=16, fill=UInt8(0)))
        request.attach(0, List[UInt8](length=32, fill=UInt8(0)))
        assert_equal(request.attached_count(), 1)
        assert_equal(len(request.attached(0)), 32)
        var overlapping = False
        try:
            request.attach(4, List[UInt8](length=1, fill=UInt8(0)))
        except e:
            overlapping = True
        assert_true(overlapping)
        var number = ioctl_request(
            IoctlDirection.READ, UInt8(ord("i")), 13, len(request.block)
        )
        assert_true(number != 0)
    finally:
        for name in [link, path]:
            if exists(name):
                remove(name)
        rmdir(dir)
```

A UDP datagram goes from one socket to another on loopback, and the receive
names its sender; a socket that may broadcast says so when it is bound. A
service tells the socket at a path that it is ready with one datagram that
never waits, and a send to a path where nothing is answers ENOENT:

```mojo module
from std.testing import assert_equal, assert_true
from std.os import chdir, remove, rmdir
from std.pathlib import cwd
from std.tempfile import mkdtemp
from libc.sys_error import Errno
from libc.udp_socket import (
    Ipv4Address,
    UdpEndpoint,
    udp_bind,
    udp_local,
    udp_recv_from,
    udp_send_to,
)
from libc.unix_datagram import UnixAddress, unix_datagram_bind, unix_datagram_send
from libc.unix_socket import recv_frame


def main() raises:
    var server = udp_bind(UdpEndpoint(Ipv4Address.LOOPBACK, 0), broadcast=True)
    var client = udp_bind(UdpEndpoint(Ipv4Address.LOOPBACK, 0))
    var hello = List[UInt8]("hello".as_bytes())
    _ = udp_send_to(client.raw(), Span(hello), udp_local(server.raw()))
    var buf = List[UInt8](length=16, fill=0)
    var got = udp_recv_from(server.raw(), Span(buf))
    assert_equal(got.byte_count, 5)
    assert_true(got.sender == udp_local(client.raw()))
    assert_equal(String(got.sender.address), "127.0.0.1")
    _ = server^
    _ = client^

    # Socket addresses hold short paths: name the socket relative to a fresh
    # directory, entered.
    var home = String(cwd())
    var dir = mkdtemp()
    chdir(dir)
    var notify = unix_datagram_bind(UnixAddress.path("notify.sock"))
    var ready = List[UInt8]("READY=1".as_bytes())
    assert_equal(unix_datagram_send(UnixAddress.path("notify.sock"), Span(ready)), 7)
    assert_equal(recv_frame(notify.raw(), Span(buf)).byte_count, 7)
    _ = notify^
    var missing = Errno.OTHER
    try:
        _ = unix_datagram_send(UnixAddress.path("gone.sock"), Span(ready))
    except e:
        missing = e.errno  # a SysError: its errno is the same on every platform
    assert_true(missing == Errno.ENOENT)
    remove(dir + "/notify.sock")
    chdir(home)
    rmdir(dir)
```

## Files

| file | what it holds |
|---|---|
| `posix.mojo` | the one `getenv` and `unsetenv`, the `access(2)` probes and `_thread_self` |
| `posix_io.mojo` | `RawWriteFd` and the path helpers `fsync_path`, `fsync_dir`, `prefetch_file_into_page_cache` |
| `process_calls.mojo` | `Resource`, `Signal`, `geteuid`, `getegid`, `setuid`, `setgid`, `setgroups`, `setrlimit`, `getpriority`, `setpriority`, `kill`, `kill_group`, `execv` |
| `sys_error.mojo` | `Errno`, `SysError` |
| `trusted_open.mojo` | `TrustRule`, `TrustRefusal`, `TrustError`, `open_trusted` |
| `udp_socket.mojo` | `Ipv4Address`, `UdpEndpoint`, `ReceivedDatagram`, `udp_bind`, `udp_local`, `udp_send_to`, `udp_recv_from` |
| `unix_datagram.mojo` | `UnixAddress`, `unix_datagram_bind`, `unix_datagram_send` |
| `fd_write_all.mojo` | `write_all_fd` |
| `file_calls.mojo` | `FsType`, `fstat`, `fchown`, `fchmod`, `statfs`, `fstatfs` |
| `ioctl_calls.mojo` | `IOCTL_MAX_ATTACHED`, `IoctlRequest`, `IoctlDirection`, `ioctl_request`, `IoctlArg`, `ioctl` |
| `mount_calls.mojo` | `MountAttrs`, `open_tree_clone`, `mount_setattr`, `move_mount` |
| `namespaces.mojo` | `Namespace`, `NsListeners`, `unshare`, `setns`, `bind_in_netns` |
| `native/komira_libc_at.c` | the C of `at_calls`, `file_calls`, `ioctl_calls` and `xattr_calls`, and the errno names and kinds |
| `native/komira_libc_datagram.c` | the C of `udp_socket` and `unix_datagram` |
| `native/komira_libc_host.c` | the C of `mount_calls`, `namespaces`, `process_calls` and `xfs_quota` |
| `chunked_write.mojo` | `write_chunked` and `write_chunked_string` |
| `owned_fd.mojo` | `OwnedFd` |
| `anonymous_map.mojo` | `AnonymousMap` |
| `at_calls.mojo` | `OpenFlags`, `Resolve`, `MkdirAnswer`, `at_cwd`, `openat`, `openat2`, `mkdirat`, `unlinkat`, `renameat`, `symlinkat`, `fstatat`, `fchownat`, `fchmodat` |
| `dir_walk.mojo` | `DirEntry`, `list_dir`, `walk_dir` |
| `fd_calls.mojo` | `close_on_exec`, `fdatasync`, `fallocate_keep_size`, `punch_hole`, `FlockMode`, `FlockAnswer`, `flock_try`, `flock_unlock` |
| `path_calls.mojo` | `FsUsage`, `statvfs`, `LinkAnswer`, `link_create_only`, `FileKind`, `FileStat`, `lstat`, `readlink` |
| `native/komira_libc_posix.c` | the C shim: the `komira_*` wrappers and the memory-map counters |
| `unix_socket.mojo` | `SocketKind`, `SocketPair`, `ReceivedFrame`, `unix_socketpair`, `unix_listen`, `unix_accept`, `unix_connect`, `send_frame`, `recv_frame` |
| `xattr_calls.mojo` | `getxattr_size` |
| `xfs_quota.mojo` | `FsxAttr`, `ProjectQuotaState`, `ProjectQuota`, `fs_get_xattr`, `fs_set_xattr`, `xfs_quota_state`, `xfs_get_quota`, `xfs_set_limits` |
| `pipe.mojo` | `Pipe`, `make_pipe`, `pipe_capacity`, `set_pipe_capacity`, `splice` |
| `errno_text.mojo` | `errno_text`, and the private errno text of the errors of `fd_calls`, `path_calls`, `dir_walk` and `anonymous_map`, and of `SysError` |

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `libc`, version 0.1.0
(`mopm.toml`). The library is `src/libc/` (the Mojo files of the table above), its tests are `tests/`.
The C shim is a native library of the package, `[native.komira_libc_posix]` in `mopm.toml` (the C files of `native/`):
`mojo_package` compiles it into `libkomira_libc_posix.a`, links it into the tests of this package and of every package that
depends on it, and packs it into the package under `lib/`. A program that imports `libc` from the
installed package links that archive. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the native library, where the library and its tests are |
| `mopm.lock` | what `mopm lock` writes (with no registry reachable); the package has no dependencies, so it pins the toolchain only |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses (written by hand) |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a
source, a test, the C file, `mopm.toml`, `mopm.lock` or `mopm-toolchain.toml`, run `buildrules mojo sync`,
commit what it writes, and build `komira//src/libc:lib` on the farm.

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.libc-0.1.0-mojo1.3.0_0.conda`): the `.mojoc` and
`lib/libkomira_libc_posix.a`. `:libc` is `:lib` as komira's Mojo rules take it
(`mojo_adopted_library`): a package that lists it in `deps` links the same archive. It also compiles and runs
the README's examples above (`[tests][readme]`) against `:lib` and the archive. The shared library
`libkomira_libc_native.so.1` (`:komira_libc_native`) is the release set's packaging of the same C files.

`:libc_kernel_integration` runs `integration/test_kernel_integration.mojo` on Linux: the cases that read
/proc, or need a capability, which the tests of `tests/` may not touch. A case runs on the
side of the capability the process holds and prints `SKIP <test>: <reason>` for the other.
