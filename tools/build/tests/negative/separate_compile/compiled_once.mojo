# The object the negative cases link against: one `@export` root.
@export("neg_once")
def neg_once(a: Int) abi("Mojo") -> Int:
    return a + 1
