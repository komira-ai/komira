# An entry library's read of the build setting: inside a function body, so it
# is settled in the `mojo build` of the program that calls it, not in this
# package's `mojo precompile`, which is given no define.
from std.sys.defines import get_defined_string


def place() -> String:
    return String(get_defined_string["MOPM_RUNS_ON", "none"]())
