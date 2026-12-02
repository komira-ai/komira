"""Traits: parents, required and default methods, associated members."""


trait Shape(Movable, Copyable):
    """Something with an area."""

    comptime DT: DType
    comptime Bound: Movable
    comptime SIDES: Int = 0

    def area(self) -> Float64: ...

    def name(self) -> String:
        """The shape's name; a required method whose body follows its docstring."""
        ...

    def describe(self) -> String:
        return self.name()

    @staticmethod
    def unit() -> Self: ...


trait Marker:
    pass
