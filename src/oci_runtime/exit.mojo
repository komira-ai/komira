# =============================================================================
# oci_runtime/exit.mojo — the exit status of a `crun` command.
# =============================================================================
#
# `crun run` exits with the status of the container's process, and every
# `crun` command's status says whether it did what it was asked.
# jobscheduler's Rust driver reads a status as a shell reports it
# (`code_of` in `crates/js-contain/src/oci/crun.rs`): the exit code of a
# process that exited, `128 + n` for one a signal `n` ended (137 for the
# `SIGKILL` of an out-of-memory kill), and 128 for a status that is neither.
# =============================================================================


@fieldwise_init
struct CrunExit(Copyable, Movable, Writable):
    """How a `crun` process ended: its exit code (`code`, 0 to 255) when it
    exited, the number of the signal that ended it (`signal`) when one did;
    neither for a status that is a stop or a continue. It writes
    `exit <code>`, `signal <n>` or `no exit`."""

    var code: Optional[Int32]
    var signal: Optional[Int32]

    @staticmethod
    def from_wait_status(status: Int32) -> CrunExit:
        """The end that the status word `status` of `waitpid` (or the
        `wait4` of a `crun`'s reaper) encodes: an exit when its low seven
        bits are 0 (the code is the next eight), a signal when they are
        that signal's number, neither when they are 0x7f (a stop, and the
        0xffff of a continue)."""
        var low = status & Int32(0x7F)
        if low == Int32(0):
            return CrunExit(Optional[Int32]((status >> 8) & Int32(0xFF)), None)
        if low == Int32(0x7F):
            return CrunExit(None, None)
        return CrunExit(None, Optional[Int32](low))

    def shell_code(self) -> Int32:
        """The status as a shell reports it: the exit code, else 128 plus
        the signal's number, else 128."""
        if self.code:
            return self.code.value()
        if self.signal:
            return Int32(128) + self.signal.value()
        return Int32(128)

    def write_to(self, mut writer: Some[Writer]):
        if self.code:
            writer.write("exit ", self.code.value())
        elif self.signal:
            writer.write("signal ", self.signal.value())
        else:
            writer.write("no exit")
