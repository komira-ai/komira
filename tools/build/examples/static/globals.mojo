# The global table of the static runtime (third_party/mojo_compiler_rt,
# README.md): the standard library makes its globals through
# KGEN_CompilerRT_GetOrCreateGlobal and destroys them through
# KGEN_CompilerRT_DestroyGlobals after `main` returns. Called here by name with
# integer values, so each rule of the table shows in the output:
#
#   - `init` runs once per name: the second lookup of "first" prints no "init";
#   - two names are two globals;
#   - a null (0) result of `init` is not stored: "none" runs `init` again;
#   - at exit each stored value reaches its `destroy`, the last made first.
from std.ffi import external_call


def _init_first() -> Int:
    print("init first")
    return 11


def _init_second() -> Int:
    print("init second")
    return 22


def _init_none() -> Int:
    print("init none")
    return 0


def _destroy(value: Int):
    print("destroy", value)


def _get[name: StaticString, init: def() thin -> Int]() -> Int:
    return external_call["KGEN_CompilerRT_GetOrCreateGlobal", Int](
        name, init, _destroy
    )


def main():
    print("first", _get["first", _init_first]())
    print("first", _get["first", _init_first]())
    print("second", _get["second", _init_second]())
    print("none", _get["none", _init_none]())
    print("none", _get["none", _init_none]())
