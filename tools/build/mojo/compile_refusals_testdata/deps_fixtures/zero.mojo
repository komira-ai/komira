# Refused: the library of `deps` asserts its parameter is positive.
from compile_refusals_dep.checked import positive


def main():
    print(positive[0]())
