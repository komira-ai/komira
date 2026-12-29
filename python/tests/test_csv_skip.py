"""The CSV skip (the number of lines skipped before the header) of
`Native.csv_binding`, which `komira.read_csv(skiprows=...)` reaches, on the
stand-ins of ABI 1.17 and 1.12 (fake_libkomira.c):

- on 1.17, a skip above 0 reaches komira_csv_binding_with_skip with the skip
  as given, up to the largest int64, and a skip of 0, given or left out,
  reaches komira_csv_binding, the call of before ABI 1.17;
- on 1.12, a skip of 0 is served by komira_csv_binding, and a skip above 0
  raises KomiraError naming komira_csv_binding_with_skip and ABI 1.17 and
  reaches no call;
- on both, a boolean, a non-integer, a negative skip and one past the largest
  int64 are refused before any call.

    test_csv_skip.py --lib-dir <dir> --runtime-dir <dir> --fake <name> --version <n>

`<dir>/<name>/libkomira.so` is a stand-in of fake_libkomira.c reporting
version `<n>` (`--runtime-dir`, which the rule passes, is not read).
"""

import ctypes
import os
import sys

import komira
from komira import KomiraError, _native


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def main(args):
    def arg(name):
        return args[args.index(name) + 1]

    directory = os.path.abspath(os.path.join(arg("--lib-dir"), arg("--fake")))
    version = int(arg("--version"))
    native = _native.load(directory)
    assert native.abi_version == version, native.abi_version
    assert _native._FUNCTIONS["komira_csv_binding_with_skip"][0] == 17
    assert native.has("komira_csv_binding_with_skip") == (version == 1017)
    assert "komira_register_csv_with_skip" not in _native._FUNCTIONS

    fake = ctypes.CDLL(native.path, mode=ctypes.RTLD_LOCAL)
    fake.komira_fake_csv_binding_calls.restype = ctypes.c_int32

    def calls():
        return fake.komira_fake_csv_binding_calls()

    ctx = native.ctx_new()
    # The stand-in answers its calls in the mode the last registered name sets:
    # "ok" makes every call succeed. The call is made on the library directly.
    register = fake.komira_register_parquet
    register.restype = ctypes.c_int32
    register.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
    assert register(ctx, b"ok", b"f.parquet") == 0

    # A skip of 0 is the call of before ABI 1.17, whichever library this is.
    got = native.csv_binding(ctx, "c.csv", delimiter=";", has_header=True, all_varchar=False)
    assert got == b"csv:c.csv:59:1:0", got
    got = native.csv_binding(ctx, "c.csv", delimiter=";", has_header=True, all_varchar=False, skip=0)
    assert got == b"csv:c.csv:59:1:0", got

    def refused_before_any_call(skip, cls, message):
        before = calls()
        e = raised(
            lambda: native.csv_binding(ctx, "c.csv", delimiter=",", has_header=True, all_varchar=False, skip=skip)
        )
        assert type(e) is cls and str(e) == message, repr(e)
        assert calls() == before, (calls(), before)

    refused_before_any_call(True, TypeError, "skip must be an int, not bool")
    refused_before_any_call("1", TypeError, "skip must be an int, not str")
    refused_before_any_call(1.0, TypeError, "skip must be an int, not float")
    refused_before_any_call(-1, ValueError, "skip must be 0 or more, and fit in 64 bits, not -1")
    refused_before_any_call(2**63, ValueError, "skip must be 0 or more, and fit in 64 bits, not {}".format(2**63))

    if version == 1017:
        got = native.csv_binding(ctx, "c.csv", delimiter=";", has_header=True, all_varchar=False, skip=2)
        assert got == b"csv:c.csv:59:1:0:2", got
        got = native.csv_binding(ctx, "c.csv", delimiter=",", has_header=False, all_varchar=True, skip=2**63 - 1)
        assert got == b"csv:c.csv:44:0:1:9223372036854775807", got
    else:
        before = calls()
        e = raised(lambda: native.csv_binding(ctx, "c.csv", delimiter=",", has_header=True, all_varchar=False, skip=2))
        path = os.path.join(directory, _native._LIB_NAME)
        want = "komira_csv_binding_with_skip needs libkomira ABI version 1.17; the library at {} is 1.12".format(path)
        assert type(e) is KomiraError and str(e) == want, repr(e)
        assert e.status is None, e.status
        assert calls() == before, (calls(), before)
    print("csv_skip: libkomira {} serves the CSV skip as the library allows".format(komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
