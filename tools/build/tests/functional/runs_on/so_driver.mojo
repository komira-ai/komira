# The driver of so_cov_machine_owned: loads ./so_cov_machine_owned.so, where
# the gate (and a coverage run) stages it, and calls runs_on_probe.
from std.ffi import OwnedDLHandle


def main() raises:
    var lib = OwnedDLHandle("./so_cov_machine_owned.so")
    var got = lib.call["runs_on_probe", Int32](Int32(5))
    if got != 5:
        raise Error("runs_on_probe(5) = " + String(got))
