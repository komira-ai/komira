# fuse

The Linux FUSE kernel protocol, as the bytes a server reads from and writes to
`/dev/fuse`: the structs of the uapi `fuse.h` of protocol 7.45, the request
decoder, the reply header, the READDIR and READDIRPLUS lists, and INIT; and
the device and the mount: a `/dev/fuse` descriptor opened, cloned, read and
written, a mount through `mount(2)` or `fusermount3`, its unmount and its
abort. The codec reads no clock and makes no system call; the device and the
mount make theirs through the package's own C shim. The protocol is the one
`tsfuse`, the FUSE library of
[tierstore](https://github.com/komira-ai/tierstore), speaks, and the tests hold
its goldens byte for byte.

- `parse_request(frame)` reads `fuse_in_header` from the bytes one read of the
  device returned, and the body up to the header's `len`. It refuses, by name,
  a frame shorter than the header (`SHORT_HEADER`), a `len` below the header
  (`BAD_LENGTH`) and a `len` past the bytes read (`SHORT_FRAME`).
- `parse_operation(request)` reads the body as its opcode's arguments: a
  struct, NUL-terminated names (`name`, `second_name`), WRITE's data and
  BATCH_FORGET's nodes (`data`). The struct is read by its accessor
  (`read_in()`, `init_in()`, ...). It refuses an opcode the package does not
  implement (`UNIMPLEMENTED_OPCODE`), a body shorter than the arguments
  (`SHORT_BODY`) and a name with no NUL (`MISSING_NUL`). An `Operation` holds
  spans of the frame: nothing is copied.
- `Opcode` is the opcodes decoded, each its uapi value: LOOKUP, FORGET,
  GETATTR, SETATTR, READLINK, SYMLINK, MKNOD, MKDIR, UNLINK, RMDIR, RENAME,
  LINK, OPEN, READ, WRITE, STATFS, RELEASE, FSYNC, SETXATTR, REMOVEXATTR,
  FLUSH, INIT, OPENDIR, READDIR, RELEASEDIR, CREATE, INTERRUPT, DESTROY,
  BATCH_FORGET, READDIRPLUS and RENAME2.
- Every struct (`InHeader`, `ReadIn`, `EntryOut`, `InitOut`, ...) has its
  `SIZE`, `decode(bytes)` and `encode()`; a padding or unused field is written
  as zeros. `OutHeader.success(unique, payload_len)` and
  `OutHeader.failure(unique, errno)` head a reply.
- `DirentBuf` and `DirentPlusBuf` hold the records of a READDIR and a
  READDIRPLUS reply, each padded to 8 bytes, within the request's size: `push`
  answers False when a record does not fit, and refuses a name the kernel
  refuses (`INVALID_NAME`).
- `InitConfig.tree()` and `InitConfig.put()` negotiate INIT: the flags their
  mount kind asks for, granted where the kernel offers them, the smaller minor
  version, and the limits. A kernel older than 7.23 is refused
  (`UNSUPPORTED_PROTOCOL`).
- Every refusal raises `FuseError`: `refusal` is a `FuseRefusal`, and
  `errno()` is the errno the request is answered with (`ENOSYS` for an opcode
  not implemented, `EPROTO` for a kernel too old, `EIO` otherwise).

The device and the mount:

- `FuseDevice.open(path)` opens `/dev/fuse` (`DEV_FUSE`, the default;
  refused `OPEN`). `FuseDevice.from_fd(fd)` takes a descriptor already open
  (one a supervisor held, or a socket standing in for the device), and
  `raw()` lends its number.
  `clone_reader()` opens it again and binds it to the same connection with
  `FUSE_DEV_IOC_CLONE` (refused `CLONE` for a descriptor no mount made): the
  clone reads from the connection's one input queue and has its own
  processing queue, so a reply goes to the descriptor that read its request.
  `read_frame(buffer)` is one read, one whole request, and 0 once the
  connection is gone; `write_reply(bytes)` is one write of one whole reply.
- `Mounter().mount(mountpoint, options)` mounts with `mount(2)` (it needs
  CAP_SYS_ADMIN) and, when that answers EPERM, with `fusermount3`, which
  passes the descriptor back over a socket. It returns a `Mounted`: the
  `device` (the kernel's INIT is waiting on it) and the `mount`. A
  `Mounter`'s `device`, `fusermount` and `connections` default to
  `DEV_FUSE`, `FUSERMOUNT` (found on PATH) and `CONNECTIONS`
  (`/sys/fs/fuse/connections`).
  `mount_syscall` and `mount_fusermount` take one way only. A mount point
  that is missing (`MOUNTPOINT_MISSING`) or not a folder
  (`MOUNTPOINT_NOT_DIRECTORY`) is refused before the device is opened or the
  helper started.
- `MountOptions.tree(fsname)` (`ro`, `nosuid`, `nodev`,
  `default_permissions`, `allow_other`, subtype `tsfuse`) and
  `MountOptions.put(fsname)` (the same, writable); `kernel_data`,
  `fusermount_options` and `fstype` are the strings each way reads. An
  fsname or subtype that is empty or holds a comma, `=`, NUL or whitespace
  is refused `INVALID_OPTION`.
- `Mount`: `mountpoint()`, `method()` (a `MountMethod`: `SYSCALL` or
  `FUSERMOUNT`, which decides how it is unmounted), `connection()` (a
  `ConnectionId`: the mount point's device number, the folder of the
  connection under `CONNECTIONS`), `abort()` (its `abort` file, root's), and
  `unmount(lazy)` (`umount2(2)`, or `fusermount3 -u`). `Mount.adopt` is the
  mount another process made.
- Every failure raises `MountError`: `refusal` is a `MountRefusal`, `errno`
  the failing system call's errno (0 when none failed), and the message
  names the path or the program and the errno (`ENOENT (errno 2)`). The
  refusals: `INVALID_OPTION`, `MOUNTPOINT_MISSING`,
  `MOUNTPOINT_NOT_DIRECTORY`, `OPEN`, `CLONE`, `SYSCALL`, `SPAWN`, `HELPER`
  (the helper exited non-zero: its status and stderr), `NO_DESCRIPTOR` (it
  exited 0 and passed none), `SOCKET`, `UNMOUNT`, `CONNECTION`, `ABORT`,
  `READ` and `WRITE`.
- FUSE mounts are Linux's. Elsewhere the device and mount calls refuse with
  ENOSYS; the codec and the options work everywhere.

Integers are little-endian, the byte order of komira's Linux platforms.

## Examples

A READ request, as the kernel writes it, decoded, and the header of its reply:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from fuse import (
    InHeader,
    Opcode,
    OutHeader,
    ReadIn,
    parse_operation,
    parse_request,
)

var frame = InHeader(
    len=UInt32(InHeader.SIZE + ReadIn.SIZE), opcode=15, unique=7, nodeid=2
).encode()
ReadIn(fh=3, offset=4096, size=8192).encode_into(frame)

var request = parse_request(Span(frame))
var op = parse_operation(request)
assert_true(op.opcode == Opcode.READ)
var read = op.read_in()
assert_equal(read.offset, 4096)
assert_equal(read.size, 8192)

var reply = OutHeader.success(request.header.unique, 5).encode()
assert_equal(len(reply), 16)
assert_equal(OutHeader.decode(Span(reply)).len, 21)
```

A frame cut short is refused by name:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from fuse import InHeader, parse_request

var frame = InHeader(len=64, opcode=3, unique=1).encode()
var refusal = String()
try:
    _ = parse_request(Span(frame))
except e:
    refusal = String(e.refusal)
assert_equal(refusal, "SHORT_FRAME")
```

INIT from a kernel that offers every flag, and a READDIR list:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from fuse import DirentBuf, EntryKind, InitConfig, InitFlags, InitIn

var init = InitIn(
    major=7, minor=45, max_readahead=1 << 20, flags=0xFFFF_FFFF, flags2=0xFF
)
var outcome = InitConfig.tree().negotiate(init)
assert_true(outcome.accepted())
assert_equal(outcome.reply.minor, 45)
assert_equal(outcome.reply.max_readahead, 128 * 1024)
assert_true(outcome.terms.value().granted.contains(InitFlags.HAS_RESEND))

var entries = DirentBuf(64)
assert_true(entries.push(2, 1, EntryKind.FILE, "a.txt".as_bytes()))
assert_true(entries.push(3, 2, EntryKind.DIRECTORY, "lib".as_bytes()))
assert_false(entries.push(4, 3, EntryKind.FILE, "z".as_bytes()))
assert_equal(len(entries.as_bytes()), 64)
```

The options of a tree mount, as `mount(2)` and `fusermount3` read them, and a
mount on a missing folder, refused before `/dev/fuse` is opened:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from std.os import rmdir
from std.tempfile import mkdtemp
from fuse import MountOptions, Mounter

var options = MountOptions.tree("tierstore")
assert_equal(
    options.fusermount_options(),
    "ro,nosuid,nodev,default_permissions,allow_other,"
    + "fsname=tierstore,subtype=tsfuse",
)
assert_equal(options.fstype(), "fuse.tsfuse")

var dir = mkdtemp()
var refusal = String()
try:
    _ = Mounter().mount(dir + "/absent", options)
except e:
    refusal = String(e.refusal)
rmdir(dir)
assert_equal(refusal, "MOUNTPOINT_MISSING")
```
