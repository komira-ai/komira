"""covtop: the upper of the two libraries compiled into covduo, over covlow."""

from covlow.arith import low_ran, low_unrun
from covlow.gen import low_generated


def top_ran(x: Int) -> Int:
    return low_generated(low_ran(x))


def top_unrun(x: Int) -> Int:
    return low_unrun(x)
