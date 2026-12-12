# =============================================================================
# sql_shell/_input.mojo -- the shell's input, a line at a time, and Ctrl-C
# =============================================================================
#
# FFI-BOUNDARY: native/komira_sql_input.c (`:komira_sql_input`, linked into
# this package): isatty, a poll of one descriptor with a time limit, and one
# read into a buffer. The descriptor is the caller's; nothing here opens or
# closes it. The buffer of a read is a List[UInt8] this module owns, borrowed
# for the one call, which writes at most its length and keeps no pointer.
"""Lines of a descriptor, read while watching for Ctrl-C."""

from std.ffi import external_call

from .interrupt import SigintMark

comptime WAIT_MS: Int32 = 100
"""How long one wait for input lasts before the latch is asked again."""
comptime READ_BYTES = 65536

comptime LINE = 0
"""A line was read: its text, with its LF when it had one."""
comptime END = 1
"""The input ended with no text left."""
comptime INTERRUPTED = 2
"""A SIGINT came after the mark while no line was complete."""


def is_terminal(fd: Int32) -> Bool:
    """Whether `fd` is a terminal."""
    return external_call["komira_sql_input_is_terminal", Int32](fd) == 1


@fieldwise_init
struct InputLine(Movable):
    """What `ShellInput.next_line` read: its kind (LINE, END or INTERRUPTED)
    and, for LINE, the text."""

    var kind: Int
    var text: String


struct ShellInput(Movable):
    """The lines of the descriptor `fd`, which this value reads and never
    closes."""

    var fd: Int32
    var _pending: List[UInt8]
    var _ended: Bool

    def __init__(out self, fd: Int32):
        self.fd = fd
        self._pending = List[UInt8]()
        self._ended = False

    def _take(mut self, end: Int) -> String:
        """The first `end` bytes held, as text (bytes that are not UTF-8
        replaced), dropped from what is held."""
        var text = String(from_utf8_lossy=Span(self._pending)[0:end])
        var rest = List[UInt8]()
        for i in range(end, len(self._pending)):
            rest.append(self._pending[i])
        self._pending = rest^
        return text^

    def next_line(mut self, mark: SigintMark) raises -> InputLine:
        """The next line, its LF kept (the last line of the input may have
        none). Before each wait for more input it asks whether a SIGINT came
        after `mark`, and answers INTERRUPTED if one did, keeping
        what it had read. Raises when the descriptor cannot be read."""
        while True:
            for i in range(len(self._pending)):
                if self._pending[i] == UInt8(ord("\n")):
                    return InputLine(LINE, self._take(i + 1))
            if self._ended:
                if len(self._pending) > 0:
                    return InputLine(LINE, self._take(len(self._pending)))
                return InputLine(END, String(""))
            if mark.since() > 0:
                return InputLine(INTERRUPTED, String(""))
            var ready = Int(external_call["komira_sql_input_wait", Int32](self.fd, WAIT_MS))
            if ready == 0:
                continue
            if ready < 0:
                raise Error("the input cannot be read: poll failed with errno " + String(-ready))
            var buf = List[UInt8](length=READ_BYTES, fill=0)
            # SAFETY: `buf` holds READ_BYTES bytes this frame owns, borrowed for
            # the call, which writes at most that many and keeps no pointer;
            # it is read below, so it lives past the call.
            var n = Int(
                external_call["komira_sql_input_read", Int64](
                    self.fd, buf.unsafe_ptr(), Int64(READ_BYTES)
                )
            )
            if n == -4:  # EINTR: a signal came first; ask the latch again
                continue
            if n < 0:
                raise Error("the input cannot be read: read failed with errno " + String(-n))
            if n == 0:
                self._ended = True
            for i in range(n):
                self._pending.append(buf[i])
