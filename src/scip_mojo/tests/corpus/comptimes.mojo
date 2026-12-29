"""Compile-time declarations at module level and in bodies."""

comptime LIMIT = 100
"""The largest batch."""

comptime NAME: String = "corpus"  # a trailing comment, with a "#" in it
comptime Pair[a: DType, b: DType] = (
    SIMD[a, 1],
    SIMD[b, 1],
)
comptime Wide[
    dt: DType,
    width: Int,
] = SIMD[dt, width]
comptime TEXT = """
def not_a_function():
    struct NotAStruct:
"""


def kernel[width: Int]() -> Int:
    comptime step = width * 2
    comptime if width > 4:
        comptime inner = 1
    comptime for lane in range(width):
        _ = lane
    comptime assert width > 0, "width is positive"
    return step
