# Runs covduo's code through the loader: 5 -> 5 * 3 + 1 (covlow) -> + 4 (its
# generated source).
from std.testing import assert_equal

from covload import duo_ran


def main() raises:
    assert_equal(duo_ran(5), 20)
