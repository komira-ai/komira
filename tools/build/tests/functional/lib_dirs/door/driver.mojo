from std.ffi import OwnedDLHandle
from std.sys import CompilationTarget

comptime LIB = "./libdoor.dylib" if CompilationTarget.is_macos() else "./libdoor.so"


def main() raises:
    # The value is the consumer's test's to judge: the gate holds that the
    # export is there.
    var lib = OwnedDLHandle(LIB)
    if not lib.check_symbol("door_value"):
        raise Error("libdoor exports no door_value")
