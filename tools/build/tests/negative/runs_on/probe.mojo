# The source of the refused shared library: never compiled.
@export
def runs_on_probe(a: Int32) abi("C") -> Int32:
    return a
