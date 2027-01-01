# Calls a symbol compiled_once.mojo does not define, so its link fails.
@extern("neg_missing")
def neg_missing(a: Int) abi("Mojo") -> Int:
    ...


def main() raises:
    print(neg_missing(1))
