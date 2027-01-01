# =============================================================================
# error.mojo: the error every call of the package raises
# =============================================================================
#
# A `CgroupError` says what was being done (`kind`), to which file or
# directory (`path`), and why (`detail`). It writes
# `<kind> <path>: <detail>`, for example
# "write /sys/fs/cgroup/a/cpu.weight: Invalid argument" or
# "parse /sys/fs/cgroup/a/memory.events: no oom_kill count".
#
# A caller tells the answers it acts on apart by `kind`, never by the text:
# `READ`, `WRITE`, `MAKE` and `REMOVE` are a file or directory call that
# failed (the detail is the system's message), `PARSE` is a file whose text is
# not what the kernel writes there, and `REFUSED` is an argument refused
# before any call (a leaf name holding a `/`, a `cpu.weight` out of range).
# =============================================================================


@fieldwise_init
struct CgroupErrorKind(Equatable, ImplicitlyCopyable, Writable):
    """What a `CgroupError` was doing when it failed."""

    var _kind: Int32

    # Reading a cgroup file (or `/proc/self/cgroup`) failed.
    comptime READ = CgroupErrorKind(0)
    # Writing a cgroup file failed: the kernel refused the value, or the
    # process may not write the file.
    comptime WRITE = CgroupErrorKind(1)
    # Making a child cgroup failed: it exists, or the parent may not be
    # written.
    comptime MAKE = CgroupErrorKind(2)
    # Removing a cgroup failed: a process or a file is still in it, or it is
    # not a directory.
    comptime REMOVE = CgroupErrorKind(3)
    # A file was read, but its text is not what the kernel writes there.
    comptime PARSE = CgroupErrorKind(4)
    # An argument was refused before any file was touched.
    comptime REFUSED = CgroupErrorKind(5)

    def __eq__(self, other: Self) -> Bool:
        return self._kind == other._kind

    def write_to(self, mut writer: Some[Writer]):
        if self._kind == 0:
            writer.write("read")
        elif self._kind == 1:
            writer.write("write")
        elif self._kind == 2:
            writer.write("make")
        elif self._kind == 3:
            writer.write("remove")
        elif self._kind == 4:
            writer.write("parse")
        else:
            writer.write("refuse")


struct CgroupError(Copyable, Movable, Writable):
    """A cgroup call that failed: what it was doing, to which path, and why.
    It writes `<kind> <path>: <detail>`."""

    var kind: CgroupErrorKind
    var path: String
    var detail: String

    def __init__(
        out self, kind: CgroupErrorKind, var path: String, var detail: String
    ):
        self.kind = kind
        self.path = path^
        self.detail = detail^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind, " ", self.path, ": ", self.detail)
