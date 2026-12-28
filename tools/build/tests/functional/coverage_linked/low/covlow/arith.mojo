# The lines a linked run must report for tests//functional/coverage_linked/low:
# those of low_ran run, those of low_unrun not.
def low_ran(x: Int) -> Int:
    var y = x * 3
    return y + 1


def low_unrun(x: Int) -> Int:
    var y = x - 1
    return y * 5
