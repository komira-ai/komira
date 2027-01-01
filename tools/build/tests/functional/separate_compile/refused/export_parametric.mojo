# A generic function cannot be an `@export` root: an object compiled once
# cannot hold it for other programs to instantiate.
@export("sep_once_twice")
def sep_once_twice[T: Intable](x: T) abi("Mojo") -> Int:
    return Int(x) * 2
