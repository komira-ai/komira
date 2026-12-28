"""Locals: what a function body declares, and the block each is seen in."""


def bindings(items: List[String], path: String) raises -> Int:
    var total = 0
    var later: Int
    var typed: List[Int] = List[Int]()
    ref first = items[0]
    var (head, tail) = (1, 2)
    var _ = len(items)
    _ = typed
    implicit = head + tail
    annotated: Int = 3
    total += implicit
    for item in items:
        var size = len(item)
        total += size
    for ref r in items:
        _ = r
    for var i in range(3):
        later = i
    for _ in range(2):
        pass
    with open(path, "r") as handle:
        total += len(handle.read())
    try:
        raise Error("x")
    except err:
        _ = err
    try:
        pass
    except Error:
        pass
    if total > 0:
        var size = 1
        total += size
    else:
        var size = 2
        total += size

    @parameter
    def helper(k: Int) -> Int:
        var doubled = k * 2
        return doubled

    return total + first.byte_length() + annotated + helper(1)


def other() -> Int:
    var total = 1
    return total
