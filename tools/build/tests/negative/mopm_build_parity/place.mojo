# Prints the place its build setting names. With no setting it does not
# compile: the assert's message names what is missing.
from std.sys.defines import get_defined_string


def main():
    comptime assert get_defined_string["MOPM_RUNS_ON", ""]() != "", "place.mojo needs the build setting"
    print("runs-on=" + get_defined_string["MOPM_RUNS_ON", ""]())
