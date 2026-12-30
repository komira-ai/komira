# Opens covduo by its file name and runs its code: 5 -> 5 * 3 + 1 (covlow) ->
# + 4 (its generated source).
from std.ffi import OwnedDLHandle
from std.testing import assert_equal


def main() raises:
    # FFI-BOUNDARY: the handle owns the open library and closes it when it is
    # dropped; the call passes and returns plain integers, so there is no
    # pointer for either side to free.
    var lib = OwnedDLHandle("covduo.so")
    assert_equal(Int(lib.call["duo_ran", Int32](Int32(5))), 20)
