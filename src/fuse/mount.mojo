# =============================================================================
# fuse/mount.mojo — mounting with `mount(2)` or `fusermount3`, the unmount,
# and the abort of a connection.
# =============================================================================
#
# Ported from `Mounter` and `Mount` of `crates/tsfuse/src/mount.rs`
# (komira-ai/tierstore). `mount(2)` takes the device's descriptor in its data
# string (`fd=`, `rootmode`, `user_id`, `group_id`) and needs CAP_SYS_ADMIN;
# without it, `fusermount3` mounts and passes the descriptor back over a
# socket (`_FUSE_COMMFD`). The unmount is `umount2(2)` or `fusermount3 -u`,
# and the abort writes `/sys/fs/fuse/connections/<n>/abort`.
#
# A mount point that is missing, or is not a folder, is refused before the
# device is opened or the helper started, so the refusal names it whichever
# way the mount would have gone.
# =============================================================================

from std.os.path import exists, isdir

from fuse._sys import (
    _HelperRun,
    _abort,
    _connection,
    _egid,
    _euid,
    _mount,
    _run_helper,
    _umount,
)
from fuse.device import DEV_FUSE, FuseDevice
from fuse.mount_error import MountError, MountRefusal, _checked, _need
from fuse.mount_options import MountOptions

comptime CONNECTIONS = "/sys/fs/fuse/connections"
"""The connections of the FUSE control file system."""
comptime FUSERMOUNT = "fusermount3"
"""The mount helper, found on PATH."""

# EPERM, the same number on every platform komira builds for: `mount(2)`
# without CAP_SYS_ADMIN.
comptime _EPERM: Int64 = 1


@fieldwise_init
struct MountMethod(Equatable, ImplicitlyCopyable, Writable):
    """How a mount was made: `SYSCALL` (`mount(2)`) or `FUSERMOUNT`. It
    writes its name."""

    var _value: Int

    comptime SYSCALL = MountMethod(0)
    """`mount(2)`: the process has CAP_SYS_ADMIN."""
    comptime FUSERMOUNT = MountMethod(1)
    """`fusermount3`."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("SYSCALL")
        else:
            writer.write("FUSERMOUNT")


@fieldwise_init
struct ConnectionId(Equatable, ImplicitlyCopyable, Writable):
    """The number of a FUSE connection: its folder under the connections of
    the control file system, the kernel's device number of the mount's super
    block. It writes its number."""

    var value: UInt32

    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.value)


struct Mounter(Copyable, Movable):
    """Where the mount's tools and files are: the device, the helper (a path,
    or a name looked up on PATH) and the connections folder."""

    var device: String
    var fusermount: String
    var connections: String

    def __init__(
        out self,
        device: String = DEV_FUSE,
        fusermount: String = FUSERMOUNT,
        connections: String = CONNECTIONS,
    ):
        self.device = device
        self.fusermount = fusermount
        self.connections = connections

    def mount(self, mountpoint: String, options: MountOptions) raises MountError -> Mounted:
        """Mounts at `mountpoint` with `options`: `mount(2)`, and
        `fusermount3` when `mount(2)` answers EPERM. Returns the connection's
        descriptor (blocking; the kernel's INIT waits on it) and the mount.

        Refuses what `mount_syscall` refuses, except `SYSCALL` for EPERM,
        which is the helper's turn: then what `mount_fusermount` refuses."""
        return self._after_syscall(self._syscall(mountpoint, options), mountpoint, options)

    def _after_syscall(
        self, var tried: _Syscall, mountpoint: String, options: MountOptions
    ) raises MountError -> Mounted:
        """The helper's turn when `mount(2)` answered EPERM; else the mount it
        made, or its refusal."""
        if tried.rc == -_EPERM:
            return self.mount_fusermount(mountpoint, options)
        return self._made(tried^, mountpoint)

    def mount_syscall(
        self, mountpoint: String, options: MountOptions
    ) raises MountError -> Mounted:
        """Mounts with `mount(2)`, which needs CAP_SYS_ADMIN. Refuses
        `INVALID_OPTION`, `MOUNTPOINT_MISSING`, `MOUNTPOINT_NOT_DIRECTORY`,
        `OPEN` (the device) or `SYSCALL`, each before the next is tried."""
        return self._made(self._syscall(mountpoint, options), mountpoint)

    def _syscall(
        self, mountpoint: String, options: MountOptions
    ) raises MountError -> _Syscall:
        """The checks, the device opened, and `mount(2)`'s answer."""
        _check_mount(mountpoint, options)
        var device = FuseDevice.open(self.device)
        var rc = _mount(
            options.fsname,
            mountpoint,
            options.fstype(),
            options._flags(),
            options.kernel_data(device.raw(), _euid(), _egid()),
        )
        return _Syscall(rc, device^)

    def _made(self, var tried: _Syscall, mountpoint: String) raises MountError -> Mounted:
        """The mount `mount(2)` made, or its refusal `SYSCALL`."""
        _ = _checked(tried.rc, MountRefusal.SYSCALL, "mount(2) of FUSE at " + mountpoint)
        return Mounted(
            tried^.into_device(), Mount.adopt(mountpoint, MountMethod.SYSCALL, self)
        )

    def mount_fusermount(
        self, mountpoint: String, options: MountOptions
    ) raises MountError -> Mounted:
        """Mounts with `fusermount3 -o <options> -- <mountpoint>`, which
        passes the descriptor back over a socket pair whose end it finds in
        `_FUSE_COMMFD`. Refuses `INVALID_OPTION`, `MOUNTPOINT_MISSING`,
        `MOUNTPOINT_NOT_DIRECTORY`, `SPAWN` (it could not be started),
        `SOCKET`, `HELPER` (it exited non-zero: its status and stderr) or
        `NO_DESCRIPTOR` (it exited 0 and passed nothing)."""
        _check_mount(mountpoint, options)
        var args: List[String] = ["-o", options.fusermount_options(), "--", mountpoint]
        return self._helper_mounted(_run_helper(self.fusermount, args, True), mountpoint)

    def _helper_mounted(
        self, var run: _HelperRun, mountpoint: String
    ) raises MountError -> Mounted:
        """The mount the helper's `run` made, or its refusal."""
        self._helper_succeeded(run.rc, run.phase, run.status, run.stderr, mountpoint)
        _need(
            run.descriptor.is_valid(),
            MountRefusal.NO_DESCRIPTOR,
            self.fusermount + " mounted " + mountpoint + " and passed no FUSE descriptor",
        )
        return Mounted(
            FuseDevice.from_fd(run^.into_descriptor()),
            Mount.adopt(mountpoint, MountMethod.FUSERMOUNT, self),
        )

    def _helper_succeeded(
        self,
        rc: Int64,
        phase: Int,
        status: Int64,
        stderr: String,
        mountpoint: String,
    ) raises MountError:
        """Refuses `SPAWN` or `SOCKET` (`phase` 0 or 1) for a run that failed,
        and `HELPER` for a helper that exited non-zero."""
        var refusals: List[MountRefusal] = [MountRefusal.SPAWN, MountRefusal.SOCKET]
        var whats: List[String] = ["starting ", "the socket of "]
        _ = _checked(rc, refusals[phase], whats[phase] + self.fusermount)
        var message = (
            self.fusermount + " for " + mountpoint + " failed (exit status " + String(status) + ")"
        )
        if stderr.byte_length() > 0:
            message += ": " + stderr
        _need(status == 0, MountRefusal.HELPER, message)


struct _Syscall(Movable):
    """`mount(2)`'s answer (0 or -errno) and the device it was given."""

    var rc: Int64
    var device: FuseDevice

    def __init__(out self, rc: Int64, var device: FuseDevice):
        self.rc = rc
        self.device = device^

    def into_device(deinit self) -> FuseDevice:
        return self.device^


struct Mounted(Movable):
    """A mount just made: the connection's descriptor, and the mount."""

    var device: FuseDevice
    var mount: Mount

    def __init__(out self, var device: FuseDevice, var mount: Mount):
        self.device = device^
        self.mount = mount^


struct Mount(Copyable, Movable):
    """A FUSE mount: its folder, how it was made, and the tools it was made
    with (which unmount and abort it)."""

    var _mountpoint: String
    var _method: MountMethod
    var _mounter: Mounter

    def __init__(out self, mountpoint: String, method: MountMethod, mounter: Mounter):
        self._mountpoint = mountpoint
        self._method = method
        self._mounter = mounter.copy()

    @staticmethod
    def adopt(mountpoint: String, method: MountMethod, mounter: Mounter) -> Mount:
        """The mount of `mountpoint` an earlier process made by `method` with
        the tools of `mounter`: what a process that took the mount over
        unmounts or aborts."""
        return Mount(mountpoint, method, mounter)

    def mountpoint(self) -> String:
        return self._mountpoint

    def method(self) -> MountMethod:
        return self._method

    def connection(self) raises MountError -> ConnectionId:
        """The mount's connection: the device number of the mount point, read
        so that no request is sent to the file system (it may not be served).
        Refuses `CONNECTION` with the errno."""
        var id = _checked(
            _connection(self._mountpoint),
            MountRefusal.CONNECTION,
            "reading the connection of " + self._mountpoint,
        )
        return ConnectionId(UInt32(id))

    def abort(self) raises MountError:
        """Aborts the connection: every request waiting on it fails, every
        read of its descriptors answers 0, and the mount stays until it is
        unmounted. Writing the `abort` file needs root. Refuses `CONNECTION`,
        or `ABORT` naming the file."""
        var path = (
            self._mounter.connections + "/" + String(self.connection()) + "/abort"
        )
        _ = _checked(
            _abort(path),
            MountRefusal.ABORT,
            "aborting the FUSE connection through " + path,
        )

    def unmount(self, lazy: Bool) raises MountError:
        """Unmounts: `umount2(2)` (`MNT_DETACH` when `lazy`) for a mount made
        by `mount(2)`, or `fusermount3 -u -q` (`-z` when `lazy`). A mount
        that is busy and not `lazy` stays. Refuses `UNMOUNT` with the errno,
        or the helper's `SPAWN` or `HELPER`."""
        if self._method == MountMethod.SYSCALL:
            _ = _checked(
                _umount(self._mountpoint, lazy),
                MountRefusal.UNMOUNT,
                "unmounting " + self._mountpoint,
            )
        else:
            var args: List[String] = ["-u", "-q"]
            if lazy:
                args.append("-z")
            args.append("--")
            args.append(self._mountpoint)
            var run = _run_helper(self._mounter.fusermount, args, False)
            self._mounter._helper_succeeded(
                run.rc, run.phase, run.status, run.stderr, self._mountpoint
            )


def _check_mount(mountpoint: String, options: MountOptions) raises MountError:
    """Refuses invalid options, then a mount point that is missing or is not
    a folder."""
    options.check()
    _need(
        exists(mountpoint),
        MountRefusal.MOUNTPOINT_MISSING,
        "the mount point " + mountpoint + " does not exist",
    )
    _need(
        isdir(mountpoint),
        MountRefusal.MOUNTPOINT_NOT_DIRECTORY,
        "the mount point " + mountpoint + " is not a folder",
    )
