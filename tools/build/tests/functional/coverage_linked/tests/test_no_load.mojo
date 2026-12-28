# Loads no shared library: its linked run holds this file alone.
from std.testing import assert_equal


def main() raises:
    assert_equal(1 + 1, 2)
