from graphreal import Square, area
from std.testing import assert_equal


def main() raises:
    assert_equal(area(Square(3)), 9)
    print("test_graphreal: PASS")
