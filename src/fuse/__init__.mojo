# =============================================================================
# fuse — the Linux FUSE kernel protocol: the ABI structs, the request decoder,
#   the reply encoder and INIT; the device, the mount and the unmount; the
#   reply of a READ and the takeover of a live connection.
# =============================================================================
#
#   * `parse_request(frame)`: the header and the body of the bytes one read
#     of `/dev/fuse` returned; a frame too short for its header or its `len`
#     is refused by name. `parse_operation(request)`: the body read as its
#     opcode's arguments (a struct, names, WRITE's data, BATCH_FORGET's
#     nodes); an opcode the package does not implement, a short body and a
#     name with no NUL are refused by name (operation.mojo).
#   * `Opcode`: the opcodes decoded, with their uapi values (opcode.mojo).
#   * The structs of `fuse.h`, each with `SIZE`, `decode` and `encode`: the
#     headers (header.mojo; `OutHeader.success` and `OutHeader.failure` head
#     a reply), the request arguments (args_node.mojo, args_file.mojo), the
#     reply payloads (replies.mojo).
#   * `DirentBuf` and `DirentPlusBuf`: the record lists of READDIR and
#     READDIRPLUS, bounded by the request's size (dirent.mojo).
#   * `InitConfig.negotiate`: the INIT reply and the terms it sets
#     (init.mojo).
#   * `Timestamp`: a time as `fuse_attr` carries it (time.mojo); the
#     protocol's constants (abi.mojo).
#   * `FuseError`: every refusal, a `FuseRefusal` and a message, and the
#     `Errno` a refused request is answered with (error.mojo).
#
#   * `FuseDevice`: one `/dev/fuse` descriptor, opened, cloned
#     (`FUSE_DEV_IOC_CLONE`), read one request at a time and written one
#     reply at a time (device.mojo).
#   * `Mounter`: a mount through `mount(2)`, or `fusermount3` when that
#     answers EPERM, giving a `Mounted` (the descriptor and the `Mount`);
#     `Mount`: its connection, its abort and its unmount (mount.mojo), with
#     the `MountOptions` (mount_options.mojo). Every failure is a
#     `MountError`: a `MountRefusal`, the errno and a message
#     (mount_error.mojo).
#
#   * `Replier`: the right to answer one request, on the descriptor that
#     read it (replier.mojo).
#   * `ReplyPath`: the reply of a READ, by splice through a pooled pipe or by
#     `pread` and one write, from a pool of slots fixed at start that a fill
#     past it waits on; `ReplyConfig`, `Filled`, `ReplyCounts`
#     (reply_path.mojo).
#   * `Handover`: every descriptor of a connection and the terms INIT
#     agreed, as descriptors or on a socket, and `resume`, which serves them
#     again after `FUSE_NOTIFY_RESEND` (handover.mojo).
#
# The codec reads no clock and makes no system call; the device and the mount
# make theirs through the package's C shim (_dev_shim.c, called only from
# _sys.mojo). FUSE mounts are Linux's: elsewhere those calls refuse with
# ENOSYS. The ABI is protocol 7.45, the uapi header `tsfuse` pins
# (komira-ai/tierstore). Integers are little-endian, the byte order of
# komira's Linux platforms (wire_bytes.mojo).
#
# Deps: containers (`Slab`), atomic_alias (through containers), libc
# (`OwnedFd`, the errno names).
# =============================================================================

from fuse.abi import (
    FATTR_ATIME,
    FATTR_ATIME_NOW,
    FATTR_CTIME,
    FATTR_FH,
    FATTR_GID,
    FATTR_MODE,
    FATTR_MTIME,
    FATTR_MTIME_NOW,
    FATTR_SIZE,
    FATTR_UID,
    FOPEN_CACHE_DIR,
    FOPEN_DIRECT_IO,
    FOPEN_KEEP_CACHE,
    FOPEN_PASSTHROUGH,
    IN_HEADER_LEN,
    INIT_IN_COMPAT_SIZE,
    KERNEL_MINOR_VERSION,
    KERNEL_VERSION,
    MIN_KERNEL_MINOR,
    MIN_READ_BUFFER,
    NAME_MAX,
    OUT_HEADER_LEN,
    ROOT_ID,
    UNIQUE_RESEND,
)
from fuse.args_file import (
    CreateIn,
    FlushIn,
    FsyncIn,
    OpenIn,
    ReadIn,
    ReleaseIn,
    WriteIn,
)
from fuse.args_node import (
    BatchForgetIn,
    ForgetIn,
    ForgetOne,
    GetattrIn,
    InitIn,
    InterruptIn,
    LinkIn,
    MkdirIn,
    MknodIn,
    Rename2In,
    RenameIn,
    SetattrIn,
)
from fuse.device import DEV_FUSE, FuseDevice
from fuse.dirent import DirentBuf, DirentPlusBuf, EntryKind
from fuse.error import Errno, FuseError, FuseRefusal
from fuse.handover import MAX_DEVICES, TERMS_V1_LEN, Handover
from fuse.header import InHeader, OutHeader
from fuse.init import InitConfig, InitFlags, InitOutcome, MountKind, Negotiated
from fuse.mount import (
    CONNECTIONS,
    FUSERMOUNT,
    ConnectionId,
    Mount,
    Mounted,
    Mounter,
    MountMethod,
)
from fuse.mount_error import MountError, MountRefusal
from fuse.mount_options import MountOptions
from fuse.opcode import Opcode
from fuse.operation import Operation, Request, parse_operation, parse_request
from fuse.replier import Replier
from fuse.replies import (
    Attr,
    AttrOut,
    Dirent,
    DirentPlus,
    EntryOut,
    InitOut,
    Kstatfs,
    OpenOut,
    StatfsOut,
    WriteOut,
)
from fuse.reply_path import (
    MAX_SLOTS,
    SPLICE_MIN,
    Filled,
    ReplyConfig,
    ReplyCounts,
    ReplyPath,
)
from fuse.time import Timestamp
