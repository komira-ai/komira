# What `wait_for_line` (children.mojo) counts as printed, with no peer run:
# `has_whole_line` holds a line starting with the prefix only once its
# newline has arrived, so a line read in two pieces (`Listening on port 4`,
# then `0123\n`) is never taken, and its port never read, from the first.

from std.testing import assert_false, assert_true

from komira_tls_interop_e2e import has_whole_line


def test_unended_line_is_not_ready() raises:
    assert_false(has_whole_line(String("Listening on port 4"), String("Listening on port ")))
    assert_false(has_whole_line(String("Connected.\nListening on port 4"), String("Listening on port ")))
    assert_false(has_whole_line(String(""), String("Listening on port ")))


def test_ended_line_is_ready() raises:
    assert_true(has_whole_line(String("Listening on port 40123\n"), String("Listening on port ")))
    assert_true(has_whole_line(String("Connected.\nListening on port 40123\nmore"), String("Listening on port ")))


def test_prefix_starts_the_line() raises:
    assert_false(has_whole_line(String("  Listening on port 40123\n"), String("Listening on port ")))
    assert_false(has_whole_line(String("Other\n"), String("Listening on port ")))


def main() raises:
    test_unended_line_is_not_ready()
    test_ended_line_is_ready()
    test_prefix_starts_the_line()
    print("test_peer_lines PASS")
