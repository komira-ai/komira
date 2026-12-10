# The library's welded test. Its build is given no MOPM_RUNS_ON, whatever
# `-c mopm.runs_on` says: a library has no build setting.
from runs_on_plain.value import value
from std.sys.defines import get_defined_string
from std.testing import assert_equal


def main() raises:
    assert_equal(value(), 64, "value")
    assert_equal(String(get_defined_string["MOPM_RUNS_ON", "none"]()), "none", "MOPM_RUNS_ON in a welded test")
