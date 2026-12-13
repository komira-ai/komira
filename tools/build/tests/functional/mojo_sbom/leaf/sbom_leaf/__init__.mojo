# The package at the bottom of the fixture program's closure (../../BUCK): sbomprog reaches it only through
# sbom_mid, so its SBOM names it only when the closure is read transitively.


def leaf() -> Int:
    return 1
