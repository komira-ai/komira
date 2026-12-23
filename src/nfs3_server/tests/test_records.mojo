# =============================================================================
# nfs3_server/tests/test_records.mojo — `RecordReader`: ONC RPC record
# marking over TCP (RFC 5531 section 11).
# =============================================================================
#
# Each test holds that:
#   * a record of one fragment is whole once its bytes are in, whether they
#     come at once or a byte at a time, and the header may be split across
#     pushes;
#   * fragments are joined in order, empty ones included, and a record is
#     whole only after its last fragment;
#   * a whole record takes no more bytes until `next`, which lets the next
#     record in the same bytes be read;
#   * `started` is true from a header's first byte until the record is
#     whole, and false between records;
#   * a record up to `max_record_bytes` is read, and a fragment that would
#     make it longer is refused, before its bytes are kept, with a message
#     that says the sizes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import RecordError, RecordReader


def _be32(mut out: List[UInt8], value: UInt32):
    for i in range(4):
        out.append(UInt8((value >> UInt32(24 - 8 * i)) & 0xFF))


def _fragment(mut out: List[UInt8], body: List[UInt8], last: Bool):
    var word = UInt32(len(body))
    if last:
        word |= 0x8000_0000
    _be32(out, word)
    for b in body:
        out.append(b)


def _bytes(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8((i * 13 + seed) % 256))
    return out^


def _same(reader: RecordReader, want: List[UInt8]) raises:
    var got = reader.record()
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i], String(i))


def test_a_record_of_one_fragment_at_once_or_a_byte_at_a_time() raises:
    var body = _bytes(9, 1)
    var wire = List[UInt8]()
    _fragment(wire, body, True)
    var reader = RecordReader(100)
    assert_equal(reader.push(Span(wire)), len(wire))
    assert_true(reader.ready())
    _same(reader, body)

    var slow = RecordReader(100)
    for i in range(len(wire)):
        assert_false(slow.ready(), String(i))
        assert_equal(slow.push(Span(wire)[i : i + 1]), 1)
    assert_true(slow.ready())
    _same(slow, body)

    var split = RecordReader(100)
    assert_equal(split.push(Span(wire)[0:3]), 3)
    assert_false(split.ready())
    assert_equal(split.push(Span(wire)[3 : len(wire)]), len(wire) - 3)
    _same(split, body)


def test_fragments_are_joined_and_the_record_is_whole_after_the_last() raises:
    var a = _bytes(5, 2)
    var b = _bytes(7, 3)
    var wire = List[UInt8]()
    _fragment(wire, a, False)
    _fragment(wire, List[UInt8](), False)
    _fragment(wire, b, False)
    var first = len(wire)
    _fragment(wire, List[UInt8](), True)
    var reader = RecordReader(12)
    assert_equal(reader.push(Span(wire)[0:first]), first)
    assert_false(reader.ready(), "no last fragment yet")
    assert_equal(reader.push(Span(wire)[first : len(wire)]), 4)
    assert_true(reader.ready(), "an empty last fragment ends it")
    var joined = a.copy()
    for x in b:
        joined.append(x)
    _same(reader, joined)

    var empty = RecordReader(0)
    var zero = List[UInt8]()
    _fragment(zero, List[UInt8](), True)
    assert_equal(empty.push(Span(zero)), 4)
    assert_true(empty.ready())
    assert_equal(len(empty.record()), 0)


def test_a_whole_record_takes_nothing_until_next() raises:
    var one = _bytes(4, 4)
    var two = _bytes(6, 5)
    var wire = List[UInt8]()
    _fragment(wire, one, True)
    var first = len(wire)
    _fragment(wire, two, True)
    var reader = RecordReader(64)
    assert_equal(reader.push(Span(wire)), first, "up to the end of the record")
    _same(reader, one)
    assert_equal(reader.push(Span(wire)[first : len(wire)]), 0, "nothing while one waits")
    reader.next()
    assert_false(reader.ready())
    assert_equal(reader.push(Span(wire)[first : len(wire)]), len(wire) - first)
    _same(reader, two)
    reader.next()
    assert_equal(len(reader.record()), 0)


def test_started_is_true_inside_a_record_only() raises:
    var wire = List[UInt8]()
    _fragment(wire, _bytes(3, 6), False)
    _fragment(wire, _bytes(2, 7), True)
    var reader = RecordReader(64)
    assert_false(reader.started())
    _ = reader.push(Span(wire)[0:1])
    assert_true(reader.started(), "a header's first byte")
    _ = reader.push(Span(wire)[1:6])
    assert_true(reader.started(), "inside the body")
    _ = reader.push(Span(wire)[6:7])
    assert_true(reader.started(), "between fragments")
    _ = reader.push(Span(wire)[7 : len(wire)])
    assert_true(reader.ready())
    assert_false(reader.started(), "a whole record")
    reader.next()
    assert_false(reader.started(), "between records")


def test_a_record_over_its_limit_is_refused_before_its_bytes_are_kept() raises:
    var fits = List[UInt8]()
    _fragment(fits, _bytes(6, 8), False)
    _fragment(fits, _bytes(4, 9), True)
    var reader = RecordReader(10)
    assert_equal(reader.push(Span(fits)), len(fits))
    assert_true(reader.ready(), "exactly the limit")

    var over = List[UInt8]()
    _fragment(over, _bytes(6, 8), False)
    _be32(over, 0x8000_0005)
    var refused = RecordReader(10)
    var message = String()
    try:
        _ = refused.push(Span(over))
    except e:
        message = String(e)
    assert_equal(message, "a record of more than 10 bytes: a fragment of 5 bytes after 6")
    assert_equal(len(refused.record()), 6, "the long fragment's bytes are not kept")

    var one = RecordReader(-3)
    var header = List[UInt8]()
    _be32(header, 0x8000_0001)
    var none = String()
    try:
        _ = one.push(Span(header))
    except e:
        none = String(e)
    assert_equal(none, "a record of more than 0 bytes: a fragment of 1 bytes after 0")


def test_a_record_error_writes_its_message() raises:
    assert_equal(String(RecordError("why")), "why")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
