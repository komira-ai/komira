# An error raised and caught: the standard library's error path (its stack
# trace request, KGEN_CompilerRT_GetStackTrace) through the static runtime.


def _refuse() raises:
    raise Error("refused")


def main():
    try:
        _refuse()
    except e:
        print("caught", e)
