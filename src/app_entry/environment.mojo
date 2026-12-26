# =============================================================================
# environment.mojo — where the start check reads the environment from.
# =============================================================================
# The start check (start_check.mojo) reads the markers a place sets through an
# `EnvironmentSource`, so a test hands it a fixed environment and sets no real
# variable, as gcp_core's and aws_core's credential chains do:
#
#   ProcessEnvironment  the process environment, through libc.posix;
#                       what `serve` and `run` read.
#   FixedEnvironment    a map held in memory, which records every name read.
#
# This is the only file of app_entry that reads the process environment, and
# it reads only the names the start check asks for
# (tests/test_env_reads.mojo holds both).
# =============================================================================

from std.collections import Dict

from libc.posix import _read_env


trait EnvironmentSource:
    """Environment variables, read by name. An unset variable and an empty
    one both read as "", as libc.posix reads them."""

    def get(mut self, name: StaticString) -> String:
        """The value of `name`, or "" when it is unset or empty."""
        ...


struct ProcessEnvironment(EnvironmentSource, Movable, Deinitable):
    """The process environment."""

    def __init__(out self):
        pass

    def get(mut self, name: StaticString) -> String:
        return _read_env(name)


struct FixedEnvironment(EnvironmentSource, Movable, Deinitable):
    """A fixed environment held in memory. It records every name read, in
    order, so a test can assert exactly what the check looked at."""

    var values: Dict[String, String]
    """The variables, by name."""
    var reads: List[String]
    """Every name `get` was asked for, in order."""

    def __init__(out self):
        self.values = Dict[String, String]()
        self.reads = List[String]()

    def set(mut self, name: String, value: String):
        """Set `name` to `value`."""
        self.values[name] = value

    def get(mut self, name: StaticString) -> String:
        var key = String(name)
        self.reads.append(key)
        var v = self.values.get(key)
        if v:
            return v.value()
        return String("")
