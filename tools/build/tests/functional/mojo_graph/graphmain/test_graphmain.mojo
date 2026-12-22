from graphreal import Square, area
from std.testing import assert_equal


def main() raises:
    assert_equal(area(Square(4)), 16)
    print("test_graphmain: PASS")
