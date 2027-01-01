"""Any minor version of ABI major 2 loads: a 2.0 library and a later 2.x one
both bind every call the loader requires (`_native._FUNCTIONS`). Every call is
required of a 2.0 library: a library of major 2 without one is refused at
load, naming the symbol. The
generic rule for a call a later minor adds stays: a call named in `_FUNCTIONS`
with a minor above the library's is optional, bound to nothing, and raises
when it is used, naming the call and both versions; on a library of that
minor it is required, and the load is refused naming it.

    test_minor.py --lib-dir <dir> --runtime-dir <dir> --fake <name> --version <n>

`<dir>/<name>/libkomira.so` is a stand-in of fake_libkomira.c reporting
version `<n>` (`--runtime-dir`, which the rule passes, is not read).
"""

import ctypes
import os
import sys

import komira
from komira import KomiraError, LibraryLoadError
from komira import _native
from komira._credentials import AMBIENT, GcpToken


def raised(call, kind):
    try:
        call()
    except kind as e:
        return e
    raise AssertionError("the call raised nothing")


def main(args):
    def arg(name):
        return args[args.index(name) + 1]

    # Absolute, since the paths the rule passes are relative to where the
    # action started, and the loader reports the absolute path.
    directory = os.path.abspath(os.path.join(arg("--lib-dir"), arg("--fake")))
    version = int(arg("--version"))
    major, minor = divmod(version, 1000)
    have = "{}.{}".format(major, minor)
    path = os.path.join(directory, _native._LIB_NAME)
    # Two calls the stand-in does not have, as a library of a later minor
    # would add: one a minor above the library's, one of the library's own.
    later = "komira_fake_added_in_{}_{}".format(major, minor + 1)
    own = "komira_fake_added_in_{}_{}".format(major, minor)
    _native._FUNCTIONS[later] = (minor + 1, ctypes.c_int32, [])
    _native._FUNCTIONS[own] = (minor, ctypes.c_int32, [])
    try:
        got = raised(lambda: _native._bind(ctypes.CDLL(path, mode=ctypes.RTLD_LOCAL), path), LibraryLoadError)
    finally:
        del _native._FUNCTIONS[own]
    want = "libkomira at {} has ABI version {} and no symbol {}".format(path, have, own)
    assert str(got) == want, str(got)

    native = _native.load(directory)
    assert native.abi_version == version, native.abi_version
    assert komira.abi_version() == version
    # The loader binds every call it requires (the one added later is not
    # there).
    for name in _native._FUNCTIONS:
        assert native.has(name) == (name != later), name

    # A call a later minor adds raises when it is used, naming the call and
    # both versions, with no status.
    want = "{} needs libkomira ABI version {}.{}; the library at {} is {}".format(later, major, minor + 1, path, have)
    e = raised(lambda: native._fn(later), KomiraError)
    assert type(e) is KomiraError and str(e) == want and e.status is None, repr(e)
    del _native._FUNCTIONS[later]

    with komira.Session() as s:
        ctypes.CDLL(native.path).komira_fake_set_mode(b"ok")
        ctx = s._ctx
        assert native.parquet_schema(ctx, "f.parquet") == b"parquet:f.parquet"
        assert native.parquet_source(ctx, "p/*.parquet", _native.KOMIRA_HIVE_AUTO) == b"parquet_source:p/*.parquet:0"
        assert native.arrow_binding(ctx, "a.arrow") == b"arrow:a.arrow"
        assert native.orc_binding(ctx, "a.orc") == b"orc:a.orc"
        assert native.bound_source(ctx, "n") == b"bound_source:n"
        assert s._seal_credential(GcpToken("g", token="t")) is None
        assert s._seal_credential(AMBIENT) is None
        # An option reaches komira_ctx_new_with_options, which every library
        # has; naming none calls komira_ctx_new.
        komira.Session(threads=2, memory_limit=1 << 20).close()
        komira.Session(threads=None, memory_limit=None).close()
    print("minor: libkomira {} loaded".format(version))


if __name__ == "__main__":
    main(sys.argv[1:])
