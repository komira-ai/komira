"""A second program that calls the package's `sep_add` by its own symbol, left
to the object of compiled_once.mojo: the link finds no such symbol, because
that object defines it local to itself."""


@extern("sepkg::parts::sep_add(::SIMD[DType.int, 1],::SIMD[DType.int, 1])")
def sep_add(a: Int, b: Int) abi("Mojo") -> Int:
    ...


def main() raises:
    print(sep_add(2, 3))
