# fuse

The Linux FUSE kernel protocol, as the bytes a server reads from and writes to
`/dev/fuse`: the structs of the uapi `fuse.h` of protocol 7.45, the request
decoder, the reply header, the READDIR and READDIRPLUS lists, and INIT. The
package is the pure codec: it opens no device, makes no system call and reads
no clock. The protocol is the one `tsfuse`, the FUSE library of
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
