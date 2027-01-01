# A method cannot be declared `@extern`: a struct's method cannot be left to
# another object.
struct Holder(Movable):
    var n: Int

    def __init__(out self, n: Int):
        self.n = n

    @extern("sep_once_bump")
    def bump(mut self, by: Int) abi("Mojo") -> Int:
        ...


def main() raises:
    var h = Holder(4)
    print(h.bump(5))
