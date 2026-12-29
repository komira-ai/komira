# =============================================================================
# fuse/abi.mojo — the version, the limits and the flag bits of the FUSE
# kernel ABI that the package speaks.
# =============================================================================
#
# The values are those of the uapi `fuse.h` of protocol 7.45 that `tsfuse`
# pins (`crates/tsfuse/abi/fuse.h` and `src/abi/mod.rs` of
# komira-ai/tierstore). The INIT flag bits are `InitFlags`'s, in init.mojo.
# =============================================================================

comptime KERNEL_VERSION: UInt32 = 7
"""The major version of the protocol (`FUSE_KERNEL_VERSION`)."""
comptime KERNEL_MINOR_VERSION: UInt32 = 45
"""The newest minor version the package speaks (`FUSE_KERNEL_MINOR_VERSION`
of the pinned header). A newer kernel is answered with this one."""
comptime MIN_KERNEL_MINOR: UInt32 = 23
"""The oldest minor version the package speaks: from 7.23 every struct it
writes has its full size (`fuse_init_out` grew last, to 64 bytes, in 7.23),
so it writes no compat sizes."""
comptime ROOT_ID: UInt64 = 1
"""The node id of the root (`FUSE_ROOT_ID`)."""
comptime UNIQUE_RESEND: UInt64 = 1 << 63
"""The bit of a request's `unique` that marks a request the kernel resent
after `FUSE_NOTIFY_RESEND` (`FUSE_UNIQUE_RESEND`); the reply names the
`unique` as read."""
comptime MIN_READ_BUFFER: Int = 8192
"""The smallest buffer a reader may read a request into
(`FUSE_MIN_READ_BUFFER`)."""
comptime IN_HEADER_LEN: Int = 40
"""The bytes of `fuse_in_header`, the head of every request."""
comptime OUT_HEADER_LEN: Int = 16
"""The bytes of `fuse_out_header`, the head of every reply."""
comptime NAME_MAX: Int = 1024
"""The longest name the kernel takes in a directory entry (`FUSE_NAME_MAX`
of the kernel's `fs/fuse/fuse_i.h`)."""
comptime INIT_IN_COMPAT_SIZE: Int = 16
"""The bytes of `fuse_init_in` a kernel before 7.36 sends: `major`, `minor`,
`max_readahead` and `flags`."""

comptime FOPEN_DIRECT_IO: UInt32 = 1 << 0
"""`FOPEN_DIRECT_IO`: an OPEN reply's flag to bypass the page cache."""
comptime FOPEN_KEEP_CACHE: UInt32 = 1 << 1
"""`FOPEN_KEEP_CACHE`: keep the page cache of the file across this open."""
comptime FOPEN_CACHE_DIR: UInt32 = 1 << 3
"""`FOPEN_CACHE_DIR`: keep the cached listing of the directory across this
OPENDIR."""
comptime FOPEN_PASSTHROUGH: UInt32 = 1 << 7
"""`FOPEN_PASSTHROUGH`: reads and writes of this open go to the backing file
of `OpenOut.backing_id`."""

comptime FATTR_MODE: UInt32 = 1 << 0
"""`FATTR_MODE`: a SETATTR's `valid` bit for `mode`."""
comptime FATTR_UID: UInt32 = 1 << 1
"""`FATTR_UID`."""
comptime FATTR_GID: UInt32 = 1 << 2
"""`FATTR_GID`."""
comptime FATTR_SIZE: UInt32 = 1 << 3
"""`FATTR_SIZE`."""
comptime FATTR_ATIME: UInt32 = 1 << 4
"""`FATTR_ATIME`."""
comptime FATTR_MTIME: UInt32 = 1 << 5
"""`FATTR_MTIME`."""
comptime FATTR_FH: UInt32 = 1 << 6
"""`FATTR_FH`."""
comptime FATTR_ATIME_NOW: UInt32 = 1 << 7
"""`FATTR_ATIME_NOW`."""
comptime FATTR_MTIME_NOW: UInt32 = 1 << 8
"""`FATTR_MTIME_NOW`."""
comptime FATTR_CTIME: UInt32 = 1 << 10
"""`FATTR_CTIME`."""
