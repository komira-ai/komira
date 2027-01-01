"""What a program of the probe calls. `@no_inline` keeps each function a
function of its own in the object, so its symbol can be looked for."""


@no_inline
def sep_add(a: Int, b: Int) -> Int:
    """A non-generic function."""
    return a * 7 + b


struct SepCounter(Movable):
    """A struct with a method that changes it."""

    var n: Int

    def __init__(out self, n: Int):
        self.n = n

    @no_inline
    def bump(mut self, by: Int) -> Int:
        """Changes the counter and returns its new value."""
        self.n = self.n * 3 + by
        return self.n

