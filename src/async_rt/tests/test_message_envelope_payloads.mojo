# =============================================================================
# test_message_envelope_payloads.mojo
# =============================================================================
# Message[T] is the cross-worker envelope: it stores payload, src_worker and
# op_id exactly as given, for trivially copyable payloads, heap-owning
# payloads, move-only payloads, and when the envelope itself is moved.
# =============================================================================

from std.testing import TestSuite, assert_equal

from async_rt.channel.message import Message


struct _Counted(Movable, Deinitable):
    var value: Int

    def __init__(out self, value: Int):
        self.value = value


def test_int_envelope_keeps_all_three_fields() raises:
    var m = Message[Int](payload=7, src_worker=UInt16(2), op_id=Int64(900))
    assert_equal(m.payload, 7)
    assert_equal(Int(m.src_worker), 2)
    assert_equal(Int(m.op_id), 900)


def test_string_payload_survives_a_move_of_the_envelope() raises:
    var m = Message[String](
        payload=String("batch-17"), src_worker=UInt16(9), op_id=Int64(33)
    )
    var moved = m^
    assert_equal(moved.payload, String("batch-17"))
    assert_equal(Int(moved.src_worker), 9)
    assert_equal(Int(moved.op_id), 33)


def test_move_only_payload_is_carried() raises:
    var m = Message[_Counted](
        payload=_Counted(11), src_worker=UInt16(0), op_id=Int64(0)
    )
    assert_equal(m.payload.value, 11)
    assert_equal(Int(m.src_worker), 0)
    assert_equal(Int(m.op_id), 0)


def test_boundary_values_of_src_worker_and_op_id() raises:
    var hi = Message[Int](
        payload=0,
        src_worker=UInt16(65535),
        op_id=Int64(9223372036854775807),
    )
    assert_equal(Int(hi.src_worker), 65535)
    assert_equal(Int(hi.op_id), 9223372036854775807)
    var lo = Message[Int](
        payload=0, src_worker=UInt16(0), op_id=Int64(-9223372036854775807)
    )
    assert_equal(Int(lo.op_id), -9223372036854775807)


def test_fields_are_mutable_in_place() raises:
    var m = Message[Int](payload=1, src_worker=UInt16(1), op_id=Int64(1))
    m.payload = 2
    m.src_worker = UInt16(3)
    m.op_id = Int64(4)
    assert_equal(m.payload, 2)
    assert_equal(Int(m.src_worker), 3)
    assert_equal(Int(m.op_id), 4)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
