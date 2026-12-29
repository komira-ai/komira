# The static runtime's allocator (KGEN_CompilerRT_AlignedAlloc), called by
# name with integer values: each alignment gives an address that is a multiple
# of it, an alignment of 0 the preferred one (64 bytes on x86_64), and a size
# whose rounding up to the alignment overflows gives null.
#
# The blocks are not freed by name: the standard library declares
# KGEN_CompilerRT_AlignedFree with a pointer argument in every program (the
# compiler refuses a second declaration with an integer), and a fixture holds
# no pointer type. The program ends after four small blocks. Every other
# fixture frees through the standard library (its strings and lists), which
# reaches KGEN_CompilerRT_AlignedFree.
from std.ffi import external_call


def _check(alignment: Int, want: Int):
    var address = external_call["KGEN_CompilerRT_AlignedAlloc", Int](
        alignment, 100
    )
    var aligned = address != 0 and address % want == 0
    print(alignment, "aligned" if aligned else "not aligned")


def main():
    _check(0, 64)
    _check(8, 8)
    _check(64, 64)
    _check(4096, 4096)
    var huge = external_call["KGEN_CompilerRT_AlignedAlloc", Int](64, -1)
    print("overflow", "null" if huge == 0 else "not null")
