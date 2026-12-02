# The signal frame of docs/design/environment_relay.md section 6.2: the exact
# bytes for fixed inputs (with and without `share` and `cursor`), and the
# `ref` and `cursor` grammar: every byte class of `[A-Za-z0-9._~:/-]` taken,
# others refused, and the length limits at and past their edges.

from std.testing import assert_equal, assert_false, assert_true

from relay import is_signal_cursor, is_signal_ref, signal_frame, signal_text


def _rep(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def test_signal_golden_bytes() raises:
    assert_equal(
        signal_text(
            Optional[String](String("notifications/inbox/u-7f3a")),
            "inbox",
            Optional[String](String("c-000193")),
        ),
        '{"type":"stale","share":"notifications/inbox/u-7f3a","ref":"inbox","cursor":"c-000193"}',
    )
    assert_equal(
        signal_text(Optional[String](), "thread/42", Optional[String]()),
        '{"type":"stale","ref":"thread/42"}',
    )
    var frame = signal_frame(Optional[String](), "a", Optional[String]())
    var want: List[UInt8] = [0x81, 0x1A]
    want.extend(String('{"type":"stale","ref":"a"}').as_bytes())
    assert_true(frame == want)


def test_ref_and_cursor_grammar() raises:
    assert_true(is_signal_ref("AZaz09._~:/-"))
    var refused: List[String] = [" ", '"', "\\", "{", "@", "[", "`", "%", "+"]
    for i in range(len(refused)):
        assert_false(is_signal_ref("a" + refused[i]), refused[i])
        assert_false(is_signal_cursor("a" + refused[i]), refused[i])
    assert_false(is_signal_ref(""))
    assert_true(is_signal_ref(_rep("r", 256)))
    assert_false(is_signal_ref(_rep("r", 257)))
    assert_false(is_signal_cursor(""))
    assert_true(is_signal_cursor(_rep("c", 128)))
    assert_false(is_signal_cursor(_rep("c", 129)))


def main() raises:
    test_signal_golden_bytes()
    test_ref_and_cursor_grammar()
    print("PASS relay test_signal")
