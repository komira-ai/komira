"""An `if` with an `elif` in the body of a `comptime for` (test 47): the
compiler unrolls the loop into one copy of the body per iteration, all at
the body's lines and columns, so the `if` and the `elif` are each three
decisions at one location, told apart by their order."""


def lanes(x: Int) -> Int:
    var t = 0
    comptime for k in range(3):
        if x == k:
            t += 10
        elif x > k:
            t += 1
    return t
