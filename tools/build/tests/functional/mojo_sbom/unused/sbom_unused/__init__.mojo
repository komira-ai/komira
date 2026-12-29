# A package beside the fixture program (../../BUCK) that it does not depend on: its SBOM never names it.
from sbom_leaf import leaf


def unused() -> Int:
    return leaf() + 4
