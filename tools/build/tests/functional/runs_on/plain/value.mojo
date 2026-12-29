# A library that does not read the build setting: generic code names no
# place. Comments may name MOPM_RUNS_ON and MOPM_HOST, and a longer name
# holding one is not a read.
comptime MOPM_HOSTNAME_LENGTH = 64


def value() -> Int:
    return MOPM_HOSTNAME_LENGTH
