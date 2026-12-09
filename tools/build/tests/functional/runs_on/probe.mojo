# The one export of this package's C-ABI shared libraries: their gate only
# loads them; what they are compiled with is read from their commands.
@export
def runs_on_probe(a: Int32) abi("C") -> Int32:
    return a
