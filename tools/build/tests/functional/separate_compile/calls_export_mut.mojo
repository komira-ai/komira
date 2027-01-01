"""The same route for the struct method: an `@extern` declaration of the
`mut SepCounter` root. Only emitted as LLVM IR (`[calls_export_mut_ll]`): its
declaration passes the struct by value and takes it back in the result, while
compiled_once.mojo's definition takes a pointer to it."""

from sepkg.parts import SepCounter


@extern("sep_once_bump")
def sep_once_bump(mut c: SepCounter, by: Int) abi("Mojo") -> Int:
    ...


def main() raises:
    var c = SepCounter(4)
    print(sep_once_bump(c, 5), c.n)
