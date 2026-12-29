# A struct, a public function and a private one: the public symbols are the first two.


@fieldwise_init
struct Square(Copyable, Movable):
    var side: Int


def area(s: Square) -> Int:
    return s.side * s.side


def _unused() -> Int:
    return 0
