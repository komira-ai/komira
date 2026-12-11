# argv through the static runtime (KGEN_CompilerRT_SetArgV at program start,
# KGEN_CompilerRT_GetArgV in `argv()`): the count and the last segment of
# argv[0], the program's own path, whatever directory it runs from.
from std.sys import argv


def main():
    var args = argv()
    print(len(args))
    var parts = String(args[0]).split("/")
    print(parts[len(parts) - 1])
