# =============================================================================
# test_share_and_port.mojo: the inbox share and signal, and the port's own
#   values, with no socket.
# =============================================================================
#
# What each test proves:
#   * test_inbox_share_names_one_share_per_person: a sub that is a segment is
#     its own (64 bytes still is); a sub of 65 bytes, one holding a byte no
#     segment allows, one starting with `~`, and one of 256 bytes become `~`
#     and 62 hex digits of their SHA-256, each a valid share; a hashed segment
#     never equals a verbatim one.
#   * test_inbox_share_refusals: an empty sub, one with a space and one of
#     257 bytes are `relay: bad_body`; an app outside the app grammar is
#     `relay: bad_share`; the text never holds the value refused.
#   * test_the_signal_carries_no_notification: the publish body and the frame
#     the relay writes for an inbox signal are exactly `share`, `ref` `inbox`
#     and nothing else.
#   * test_distinct_people_keeps_first_appearance: repeats are dropped, order
#     is kept, an empty list stays empty.
#   * test_report_and_failure_line: `SignalReport`'s `ok`, `empty` and its
#     text, and the failure line byte for byte.
#   * test_recording_signal: the stand-in keeps each call's distinct people,
#     reports them signalled, and with `failure` set reports them all failed
#     with it; an empty call is ok either way.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from relay import is_share_id, signal_text
from relay_sdk import publish_body

from notify_signal import (
    HASHED_SEGMENT_HEX_DIGITS,
    INBOX_REF,
    InboxSignal,
    RecordingInboxSignal,
    SignalReport,
    distinct_people,
    inbox_segment,
    inbox_share,
    inbox_signal,
    signal_failure_line,
)


comptime APP = "notifications"


def _repeat(c: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += c
    return out^


def _share_error(app: String, sub: String) -> String:
    try:
        return inbox_share(app, sub).value()
    except e:
        return String(e)


def test_inbox_share_names_one_share_per_person() raises:
    assert_equal(inbox_share(APP, "u-7f3a").value(), "notifications/inbox/u-7f3a")
    assert_equal(inbox_segment("A.b_c-9"), "A.b_c-9")
    var sixty_four = _repeat("a", 64)
    assert_equal(inbox_segment(sixty_four), sixty_four, "64 bytes is still a segment")

    var hashed: List[String] = [
        "~635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0a",
        "~69b1145a03334875161ea18c1373b5703aeeff144990a9f847867ff83ed5aa",
        "~48f060ef8534edf42b500528a40308a2f006f4cdb66ec14b2456662ef08673",
        "~85e62acd750c4eb56b7b6a1d66dca5bfaac5f062608a1a893410d0288936c0",
    ]
    var subs: List[String] = [_repeat("a", 65), "alice@example.test", "~u-7f3a", _repeat("x", 256)]
    for i in range(len(subs)):
        var seg = inbox_segment(subs[i])
        assert_equal(seg, hashed[i], "sub " + String(i))
        assert_equal(seg.byte_length(), 1 + HASHED_SEGMENT_HEX_DIGITS)
        assert_true(is_share_id(inbox_share(APP, subs[i]).value()))
    # A sub spelled like a hashed segment is hashed itself, so it cannot take
    # another person's share.
    assert_true(inbox_segment(hashed[1]) != hashed[1])
    assert_true(inbox_segment(hashed[1]).startswith("~"))


def test_inbox_share_refusals() raises:
    assert_equal(_share_error(APP, ""), "relay: bad_body")
    assert_equal(_share_error(APP, "u 7f3a"), "relay: bad_body")
    assert_equal(_share_error(APP, _repeat("x", 257)), "relay: bad_body")
    assert_equal(_share_error("Notifications", "u-7f3a"), "relay: bad_share")
    assert_equal(_share_error("", "u-7f3a"), "relay: bad_share")
    assert_equal(_share_error("notifications/inbox", "u-7f3a"), "relay: bad_share")


def test_the_signal_carries_no_notification() raises:
    var signal = inbox_signal()
    assert_equal(signal.ref_, INBOX_REF)
    assert_false(Bool(signal.cursor))
    var share = inbox_share(APP, "u-7f3a")
    assert_equal(publish_body(share, signal), '{"share":"notifications/inbox/u-7f3a","ref":"inbox"}')
    assert_equal(
        signal_text(Optional[String](share.value()), signal.ref_, signal.cursor),
        '{"type":"stale","share":"notifications/inbox/u-7f3a","ref":"inbox"}',
    )


def test_distinct_people_keeps_first_appearance() raises:
    var asked: List[String] = ["u-b", "u-a", "u-b", "u-c", "u-a"]
    var got = distinct_people(asked)
    assert_equal(len(got), 3)
    assert_equal(got[0], "u-b")
    assert_equal(got[1], "u-a")
    assert_equal(got[2], "u-c")
    assert_equal(len(distinct_people(List[String]())), 0)


def test_report_and_failure_line() raises:
    var e = SignalReport.empty()
    assert_true(e.ok())
    assert_equal(String(e), "people=0 signalled=0 sockets=0 failed=0")
    var good = SignalReport(2, 2, 3, 0, String())
    assert_true(good.ok())
    var bad = SignalReport(3, 1, 1, 2, String("relay: unreachable"))
    assert_false(bad.ok())
    assert_equal(String(bad), "people=3 signalled=1 sockets=1 failed=2 failure=relay: unreachable")
    assert_equal(signal_failure_line(bad), "notify_signal: 2 of 3 inbox signals not sent: relay: unreachable")


def _through_port[S: InboxSignal](mut port: S, people: List[String]) -> SignalReport:
    return port.inbox_stale(people)


def test_recording_signal() raises:
    var r = RecordingInboxSignal()
    var twice: List[String] = ["u-a", "u-b", "u-a"]
    var first = _through_port(r, twice)
    assert_equal(String(first), "people=2 signalled=2 sockets=0 failed=0")
    r.failure = String("relay: unreachable")
    var one: List[String] = ["u-c"]
    var down = _through_port(r, one)
    assert_equal(String(down), "people=1 signalled=0 sockets=0 failed=1 failure=relay: unreachable")
    var none = _through_port(r, List[String]())
    assert_true(none.ok())
    assert_equal(len(r.calls), 3)
    assert_equal(len(r.calls[0]), 2)
    assert_equal(r.calls[0][0], "u-a")
    assert_equal(r.calls[0][1], "u-b")
    assert_equal(r.calls[1][0], "u-c")
    assert_equal(len(r.calls[2]), 0)


def main() raises:
    test_inbox_share_names_one_share_per_person()
    test_inbox_share_refusals()
    test_the_signal_carries_no_notification()
    test_distinct_people_keeps_first_appearance()
    test_report_and_failure_line()
    test_recording_signal()
    print("PASS notify_signal test_share_and_port")
