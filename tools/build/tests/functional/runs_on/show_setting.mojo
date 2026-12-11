# Prints the build setting its compile was given: MOPM_RUNS_ON, then
# MOPM_HOST, `none` for one not defined (tools/build/mojo/runs_on.bzl). Each
# program of this package that builds it holds that line as its
# expected_stdout, so the build fails unless the define reached the code.
from std.sys.defines import get_defined_string


def main():
    print(String(get_defined_string["MOPM_RUNS_ON", "none"]()), String(get_defined_string["MOPM_HOST", "none"]()))
