"""A second program that calls an `@export` root of compiled_once.mojo through
a hand-written `@extern` declaration: it links against that object."""


@extern("sep_once_add")
def sep_once_add(a: Int, b: Int) abi("Mojo") -> Int:
    ...


def main() raises:
    print(sep_once_add(2, 3))
