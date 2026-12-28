# A direct dependency of the fixture program (../../BUCK) over sbom_leaf.
from sbom_leaf import leaf


def mid() -> Int:
    return leaf() + 1
