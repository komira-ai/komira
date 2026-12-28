"""covload: opens covduo by its file name when it runs; nothing links it."""

from std.ffi import OwnedDLHandle

from covaside import aside


def duo_ran(x: Int) raises -> Int:
    """What covduo's duo_ran gives for `x`; raises where the loader cannot find covduo."""
    # FFI-BOUNDARY: the handle owns the open library and closes it when it is
    # dropped; the call passes and returns plain integers, so there is no
    # pointer for either side to free.
    var lib = OwnedDLHandle("covduo.so")
    return aside(Int(lib.call["duo_ran", Int32](Int32(x))))
