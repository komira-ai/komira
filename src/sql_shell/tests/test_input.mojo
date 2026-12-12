# =============================================================================
# The shell's input, a line at a time, while watching for Ctrl-C
# =============================================================================
#
# Covers `sql_shell._input`: `ShellInput.next_line` over pipes this test
# fills, and `is_terminal`.
#
# What each test proves:
#   * test_lines_then_the_end: lines come back one at a time with their LF,
#     a last line with no LF comes back as it is, and then the end, again on
#     each later call; a pipe is not a terminal.
#   * test_a_sigint_while_waiting: with no line complete and the input still
#     open, a SIGINT after the mark answers INTERRUPTED and keeps the partial
#     line, which a later call with a new mark completes.
#   * test_a_descriptor_that_cannot_be_read: a closed descriptor raises,
#     naming the failed read and its errno (EBADF).
from std.ffi import external_call
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.fd_write_all import write_all_fd
from libc.pipe import make_pipe
from sql_shell import SigintLatch
from sql_shell._input import END, INTERRUPTED, LINE, ShellInput, is_terminal


def test_lines_then_the_end() raises:
    var latch = SigintLatch()
    var pipe = make_pipe()
    _ = write_all_fd(pipe.write_end.raw(), "one\ntwo\nthree".as_bytes(), "test input")
    var read_end = pipe.read_end^
    var write_end = pipe.write_end^
    _ = write_end^  # closed: the input ends after "three"
    assert_false(is_terminal(read_end.raw()))
    var input = ShellInput(read_end.raw())
    var mark = latch.mark()
    var first = input.next_line(mark)
    assert_equal(first.kind, LINE)
    assert_equal(first.text, "one\n")
    assert_equal(input.next_line(mark).text, "two\n")
    var last = input.next_line(mark)
    assert_equal(last.kind, LINE)
    assert_equal(last.text, "three")
    assert_equal(input.next_line(mark).kind, END)
    assert_equal(input.next_line(mark).kind, END)
    _ = read_end^


def test_a_sigint_while_waiting() raises:
    var latch = SigintLatch()
    var pipe = make_pipe()
    _ = write_all_fd(pipe.write_end.raw(), "SELECT".as_bytes(), "test input")
    var input = ShellInput(pipe.read_end.raw())
    var mark = latch.mark()
    _ = external_call["komira_mojo_sigint_raise", Int32]()
    var stopped = input.next_line(mark)
    assert_equal(stopped.kind, INTERRUPTED)
    assert_equal(stopped.text, "")
    _ = write_all_fd(pipe.write_end.raw(), " 1;\n".as_bytes(), "test input")
    var line = input.next_line(latch.mark())
    assert_equal(line.kind, LINE)
    assert_equal(line.text, "SELECT 1;\n")
    _ = pipe^


def test_a_descriptor_that_cannot_be_read() raises:
    var latch = SigintLatch()
    var pipe = make_pipe()
    var fd = pipe.read_end.raw()
    _ = pipe^  # both ends closed: `fd` names no open descriptor
    var input = ShellInput(fd)
    var failure = String("")
    try:
        _ = input.next_line(latch.mark())
    except e:
        failure = String(e)
    assert_equal(failure, "the input cannot be read: read failed with errno 9")


def main() raises:
    var suite = TestSuite()
    suite.test[test_lines_then_the_end]()
    suite.test[test_a_sigint_while_waiting]()
    suite.test[test_a_descriptor_that_cannot_be_read]()
    suite^.run()
