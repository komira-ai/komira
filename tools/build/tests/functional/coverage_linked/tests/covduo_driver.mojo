# covduo's gate: the export is there. Its value is tests/test_load.mojo's to judge.
from std.ffi import OwnedDLHandle


def main() raises:
    var lib = OwnedDLHandle("./covduo.so")
    if not lib.check_symbol("duo_ran"):
        raise Error("covduo exports no duo_ran")
