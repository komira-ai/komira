"""Module-level functions: every header form a `def` takes."""

from std.collections import Dict


def plain():
    pass


def with_args(a: Int, b: String = "x)", c: Float64 = 1.5) -> Int:
    return a


def raising(path: String) raises -> String:
    """Reads `path`."""
    return path


def typed_raise(n: Int) raises Error:
    pass


def multi_line(
    first: Int,
    second: Dict[String, List[Int]],
    third: String = "a, b",
) raises -> Int:
    return first


def generic[T: Copyable & Movable, n: Int = 3](value: T) -> T:
    return value.copy()


def infer_only[dt: DType, //, width: Int](x: SIMD[dt, width]) -> SIMD[dt, width]:
    return x


def variadic[*Ts: Writable](*values: Int, var *rest: *Ts):
    pass


def keyword_only(a: Int, *, flag: Bool = False):
    pass


def positional_only(a: Int, b: Int, /, c: Int):
    pass


def conventions(mut acc: List[Int], var owned_s: String, ref [_] borrowed: String, out result: Int):
    result = 0


def overloaded(x: Int) -> Int:
    return x


def overloaded(x: String) -> String:
    return x


def one_liner() -> Int: return 1


def stub(x: Int): ...


def unnamed(_: Int, kept: Int) -> Int:
    return kept


def with_where[T: AnyType](x: Int) -> Int where conforms_to(T, Copyable):
    return x


def effects(x: Int) abi("C") thin -> Int32:
    return Int32(x)


def continued(a: Int) \
        -> Int:
    return a


@always_inline("nodebug")
def decorated(x: Int) -> Int:
    return x


@export
@no_inline
def exported() -> Int:
    return 0


comptime Callback = def(Int) thin -> None


def takes_callback(cb: def (Int) thin -> None, init_fn: def () thin -> Int) -> Int:
    return init_fn()


def main() raises:
    plain()
