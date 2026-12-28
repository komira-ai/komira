# covduo's two exports: tests/test_load.mojo calls duo_ran only.
from covtop import top_ran, top_unrun


@export
def duo_ran(x: Int32) abi("C") -> Int32:
    return Int32(top_ran(Int(x)))


@export
def duo_unrun(x: Int32) abi("C") -> Int32:
    return Int32(top_unrun(Int(x)))
