"""Structs: headers, fields, constructors, methods and members."""


struct Empty:
    pass


@fieldwise_init
struct Point(Copyable, Movable):
    """A point."""

    var x: Int
    """The x coordinate."""
    var y: Int

    comptime ORIGIN_X = 0
    comptime Scaled[k: Int] = Point

    def norm(self) -> Int:
        """The squared length."""
        return self.x * self.x + self.y * self.y

    def shifted(self, dx: Int) -> Point:
        var p = self.copy()
        p.x += dx
        return p^

    @staticmethod
    def origin() -> Point:
        return Point(0, 0)


struct Buffer[T: Copyable & Movable, //, capacity: Int = 16](
    Movable,
    Sized,
):
    var items: List[Self.T]

    def __init__(out self):
        self.items = List[Self.T]()

    @implicit
    def __init__(out self, value: Self.T):
        self.items = [value.copy()]

    def __init__(out self, *, copy: Self):
        self.items = copy.items.copy()

    def __init__(out self, *, deinit move: Self):
        self.items = move.items^

    def __deinit__(deinit self):
        pass

    def __len__(self) -> Int:
        return len(self.items)

    def at(ref self, i: Int) -> ref [self.items] Self.T:
        return self.items[i]

    def push[n: Int](mut self, var value: Self.T):
        self.items.append(value^)


struct Conditional[T: AnyType](Copyable where conforms_to(T, Copyable)):
    def get(self) -> Int: return 0
