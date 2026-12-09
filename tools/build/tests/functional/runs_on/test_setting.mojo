# Passes only when the build setting its compile was given (MOPM_RUNS_ON,
# MOPM_HOST) is the one its target expects (WANT_RUNS_ON, WANT_HOST, from the
# target's `defines`); `none` stands for a define that is not given.
from std.sys.defines import get_defined_string
from std.testing import assert_equal


def main() raises:
    assert_equal(String(get_defined_string["MOPM_RUNS_ON", "none"]()), String(get_defined_string["WANT_RUNS_ON", "none"]()), "MOPM_RUNS_ON")
    assert_equal(String(get_defined_string["MOPM_HOST", "none"]()), String(get_defined_string["WANT_HOST", "none"]()), "MOPM_HOST")
