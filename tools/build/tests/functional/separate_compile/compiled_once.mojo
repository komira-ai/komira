"""The package's code compiled once, into an object: two `@export` roots with
the Mojo calling convention, since a program emits only what its `main` or an
`@export` reaches."""

from sepkg.parts import SepCounter, sep_add


@export("sep_once_add")
def sep_once_add(a: Int, b: Int) abi("Mojo") -> Int:
    return sep_add(a, b)


@export("sep_once_bump")
def sep_once_bump(mut c: SepCounter, by: Int) abi("Mojo") -> Int:
    return c.bump(by)
