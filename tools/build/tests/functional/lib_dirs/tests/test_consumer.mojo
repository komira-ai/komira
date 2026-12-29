# The value comes from the shared library the build made for this run, so this
# passes only over a libdoor whose export returns 7.
from std.testing import TestSuite, assert_equal

from lib_dirs_consumer import door_value


def test_the_loaded_library_answers_seven() raises:
    assert_equal(door_value(), 7, msg="door_value of the loaded libdoor")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
