"""Typed raises on the pinned Mojo, with no komira code (rules M13).

The Mojo SDK's calls declare `raises KomiraError` (the Mojo SDK design, komira-ai/komira#2496,
"Typed raises"). This program holds every use the SDK and its README make of that, on the
compiler the repository pins:
- a typed raise caught by `except e:` gives `e` the raised type, with its fields;
- a function that `raises E` calls another that `raises E`, and the error passes through unchanged;
- a plain `raises` function (a user's `def main() raises:`) calls a function that `raises E`, and
  a caller of it catches the error as an `Error` whose text is the error's `write_to`;
- `raise e^` in an `except e:` of a typed error re-raises it to a plain `raises` caller;
- an error struct with an `Optional[String]` field and a comptime-valued enum field.

A `try` body that calls a function that `raises E` may call only functions that raise `E` (or
none): the compiler refuses a call that raises `Error` there ("cannot call function that may raise
'Error' in context that supports an error type of 'E'"). So the tests below assert after the `try`.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true


@fieldwise_init
struct Kind(Equatable, ImplicitlyCopyable, Writable):
    var value: Int
    comptime FIRST = Kind(1)
    comptime SECOND = Kind(2)

    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value

    def write_to(self, mut writer: Some[Writer]):
        writer.write("FIRST" if self.value == 1 else "SECOND")


@fieldwise_init
struct ProbeError(Copyable, Movable, Writable):
    var kind: Kind
    var code: Optional[String]
    var message: String

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def _fails(fail: Bool) raises ProbeError -> Int:
    if fail:
        raise ProbeError(Kind.SECOND, String("PROBE_CODE"), "the probe failed")
    return 7


def _passes_through(fail: Bool) raises ProbeError -> Int:
    return _fails(fail) + 1


def _plain_caller() raises -> Int:
    return _passes_through(True)


def _reraise_to_plain() raises -> Int:
    try:
        return _fails(True)
    except e:
        if e.kind == Kind.FIRST:
            return 0
        raise e^


def test_typed_raise_gives_the_type() raises:
    var caught = Optional[ProbeError](None)
    try:
        _ = _fails(True)
    except e:
        caught = e^
    assert_true(Bool(caught), "no raise")
    var e = caught.take()
    assert_true(e.kind == Kind.SECOND)
    assert_equal(e.code.value(), "PROBE_CODE")
    assert_equal(e.message, "the probe failed")


def test_typed_raise_passes_through_a_typed_caller() raises:
    var code = String("")
    try:
        _ = _passes_through(True)
    except e:
        code = e.code.value()
    assert_equal(code, "PROBE_CODE")
    assert_equal(_passes_through(False), 8)


def test_plain_caller_sees_the_written_text() raises:
    try:
        _ = _plain_caller()
        assert_true(False, "no raise")
    except e:
        assert_equal(String(e), "the probe failed")


def test_reraise_reaches_a_plain_caller() raises:
    try:
        _ = _reraise_to_plain()
        assert_true(False, "no raise")
    except e:
        assert_equal(String(e), "the probe failed")


def test_no_code_is_none() raises:
    var e = ProbeError(Kind.FIRST, None, "x")
    assert_false(Bool(e.code))
    assert_equal(String(e.kind), "FIRST")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
