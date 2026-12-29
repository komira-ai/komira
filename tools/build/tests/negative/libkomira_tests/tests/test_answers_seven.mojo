# Passes: the stand-in library answers 7.
from std.testing import assert_equal

from door_client import door_value


def main() raises:
    assert_equal(door_value(), 7, msg="door_value of the loaded libdoor")
