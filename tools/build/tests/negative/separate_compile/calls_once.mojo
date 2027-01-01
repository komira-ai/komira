# Calls the root compiled_once.mojo defines, so its link succeeds.
@extern("neg_once")
def neg_once(a: Int) abi("Mojo") -> Int:
    ...


def main() raises:
    print(neg_once(1))
