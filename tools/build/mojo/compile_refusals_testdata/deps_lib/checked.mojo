# One compile-time check, so a program that calls it wrongly is refused with
# this library's own message.


def positive[n: Int]() -> Int:
    """`n`, which must be positive."""
    comptime assert n > 0, "compile_refusals deps: n must be positive"
    return n
