# A C++ library in a static program: snappy_roundtrip.c compresses and
# uncompresses a buffer with snappy (//third_party/snappy:snappy, C++), whose
# link takes zig's libc++ built for musl.
from std.ffi import external_call


def main() raises:
    # FFI-BOUNDARY: no pointer crosses this call: it takes no argument and
    # returns an Int32 by value. The C function owns every buffer it uses
    # (its input is a static array, its output buffers are on its own stack),
    # and none outlives the call, so nothing is freed or kept on either side.
    var status = external_call["komira_static_snappy_roundtrip", Int32]()
    if status != 0:
        raise Error("snappy round trip failed at step " + String(status))
    print("snappy: ok")
