# libc

The libc and POSIX layer every package shares: one getenv, the access probes and pthread_self, file and memory-map syscall wrappers with the C shim symbols they call, chunked large writes, RAII file descriptor, Unix sockets with descriptor passing, pipes and splice.

`getenv` is declared here and nowhere else, so a program never links two
conflicting declarations of it, and the `komira_*` C shim symbols are defined
only in this package's C file. The package root re-exports nothing; import
each name from its module:

- `libc.posix_io`: `RawWriteFd`, an owning handle for a write-only file
  descriptor (`open_truncate`, `open_existing_append`,
  `open_create_exclusive`; `write_bytes`, `pwrite_at`, `writev_addr_len`,
  `seek_to_end`, `ftruncate_size`, `fsync`, `close`; it closes itself when
  dropped), and the path helpers `fsync_path`, `fsync_dir` and
  `prefetch_file_into_page_cache`.
- `libc.fd_write_all`: `write_all_fd`, which writes a whole byte span to
  a descriptor, at most `max_call_bytes` (64 MiB by default) per `write(2)`,
  and raises rather than return after a partial write.
- `libc.chunked_write`: `write_chunked` and `write_chunked_string`,
  which write to a standard-library `FileHandle` in 64 MiB pieces.
- `libc.owned_fd`: `OwnedFd`, which closes a descriptor it owns when
  dropped.
- `libc.unix_socket`: AF_UNIX sockets: `unix_socketpair` (a `SocketPair`
  of `SocketKind.STREAM` or `SocketKind.DATAGRAM`), `unix_listen`,
  `unix_accept` and `unix_connect` on a socket file, and `send_frame` and
  `recv_frame`, which send and receive one frame with at most one
  descriptor riding along (SCM_RIGHTS; a `ReceivedFrame` holds the byte
  count and the descriptor, if one came). Every socket is close-on-exec,
  and a send to a closed peer fails with EPIPE rather than raising
  SIGPIPE.
- `libc.pipe`: `make_pipe` (a close-on-exec `Pipe`), `pipe_capacity` and
  `set_pipe_capacity` (F_GETPIPE_SZ, F_SETPIPE_SZ), and `splice`, which
  moves bytes between a pipe and another descriptor in the kernel. The
  capacity calls and `splice` are Linux system calls; on macOS they raise
  ENOSYS.
- `libc.errno_text`: `errno_text`, the `<strerror text> (errno N)` form in
  which `libc.unix_socket` and `libc.pipe` name a failed system call.
- `libc.posix`: the one `getenv` (`_read_env`, and `_read_env_into`
  for secrets), the one `unsetenv` (`_unset_env`, which removes a secret's
  variable once it is read), the `access(2)` probes `_path_is_directory` and
  `_path_is_executable`, and `_thread_self`.
- The C shim (`native/komira_libc_posix.c`) holds the fixed-arity wrappers
  over the variadic and platform-width POSIX calls, including the read-only
  memory-map, `munmap` and `madvise` wrappers `byte_buffer` calls, and the
  socket, pipe and splice wrappers, which return `-errno` on failure.

## Examples

Write a file through a raw descriptor in a temporary directory, which the
example removes even if a step fails: a positional write leaves the
descriptor's offset alone, a second descriptor opened to append starts at the
end, and an exclusive create of an existing path is refused:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from std.os import remove, rmdir
from std.os.path import exists
from std.tempfile import mkdtemp
from libc.chunked_write import write_chunked_string
from libc.posix_io import RawWriteFd, fsync_dir, fsync_path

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

`write_all_fd` issues no system call for an empty span, refuses a clamp that
cannot make progress, and names the caller's context in every error. `OwnedFd`
treats a negative descriptor as nothing to close:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from libc.fd_write_all import write_all_fd
from libc.owned_fd import OwnedFd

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
try:
    _ = write_all_fd(nothing.raw(), "data".as_bytes(), "demo")
except e:
    write_error = String(e)
assert_true(write_error.startswith("demo: write(2) returned -1 for a 4-byte call"))
```

Send a descriptor over a socket pair: the receiver gets a descriptor of its
own for the same open file, and a frame sent with no descriptor gets none.
On Linux, `splice` moves the file's bytes through a pipe into a socket
without copying them through the program's memory. A listener on a socket
file takes a connection; socket addresses hold short paths (at most 107
bytes on Linux, 103 on macOS), so the example names its socket relative to
the directory it enters:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from std.io import RawFileDescriptor
from std.os import chdir, remove, rmdir
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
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

var home = String(cwd())
var dir = mkdtemp()
var path = dir + "/data.txt"
with open(path, "w") as f:
    f.write("hello, world")
chdir(dir)
try:
    var file = open(path, "r")
    var fd = Int32(RawFileDescriptor(file).value)
    var pair = unix_socketpair()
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

## Files

| file | what it holds |
|---|---|
| `posix.mojo` | the one `getenv` and `unsetenv`, the `access(2)` probes and `_thread_self` |
| `posix_io.mojo` | `RawWriteFd` and the path helpers `fsync_path`, `fsync_dir`, `prefetch_file_into_page_cache` |
| `fd_write_all.mojo` | `write_all_fd` |
| `chunked_write.mojo` | `write_chunked` and `write_chunked_string` |
| `owned_fd.mojo` | `OwnedFd` |
| `unix_socket.mojo` | `SocketKind`, `SocketPair`, `ReceivedFrame`, `unix_socketpair`, `unix_listen`, `unix_accept`, `unix_connect`, `send_frame`, `recv_frame` |
| `pipe.mojo` | `Pipe`, `make_pipe`, `pipe_capacity`, `set_pipe_capacity`, `splice` |
| `errno_text.mojo` | `errno_text` |
| `native/komira_libc_posix.c` | the C shim: the `komira_*` wrappers and the two memory-map counters |

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `libc`, version 0.1.0
(`mopm.toml`). The library is `src/libc/` (the Mojo files of the table above), its tests are `tests/`.
The C shim is a native library of the package, `[native.komira_libc_posix]` in `mopm.toml`: `mojo_package`
compiles it into `libkomira_libc_posix.a`, links it into the tests of this package and of every package that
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

`:conda` is the `.conda` of the mopm package (`mojo-komira-ai.libc-0.1.0-mojo1.2.0_0.conda`): the `.mojoc` and
`lib/libkomira_libc_posix.a`. `:libc` is `:lib` as komira's Mojo rules take it
(`mojo_adopted_library`): a package that lists it in `deps` links the same archive. It also compiles and runs
the README's examples above (`[tests][readme]`) against `:lib` and the archive. The shared library
`libkomira_libc_native.so.1` (`:komira_libc_native`) is the release set's packaging of the same C file.
