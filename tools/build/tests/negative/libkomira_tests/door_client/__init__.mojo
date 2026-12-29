"""door_client: opens the stand-in library by its file name when it runs."""

from std.ffi import OwnedDLHandle
from std.sys import CompilationTarget

comptime _LIB = "libdoor.dylib" if CompilationTarget.is_macos() else "libdoor.so"


def door_value() raises -> Int:
    """What libdoor's one export answers; raises where the loader cannot find libdoor."""
    # FFI-BOUNDARY: the handle owns the open library and closes it when it is
    # dropped; the call passes and returns plain integers, so there is no
    # pointer for either side to free.
    var lib = OwnedDLHandle(_LIB)
    return Int(lib.call["door_value", Int32]())
