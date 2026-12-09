# The dependency of the key tests (../../BUCK): one public function. b/ has the same function
# with another body; c/ has another function.


def value() -> Int:
    return _base() + 1


def _base() -> Int:
    return 40
