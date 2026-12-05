# =============================================================================
# objectstore/store_ops.mojo — the kinds of call the test wrappers tell apart
# =============================================================================
#
# `FaultStore` (fault_store.mojo) and `GateStore` (gate_store.mojo) pick the
# calls they fail, count or hold by kind. One kind covers every verb that
# does the same thing to the store:
#
#   STORE_OP_HEAD             head
#   STORE_OP_LIST             list_with_delimiter, list_page (the key is the
#                             prefix listed)
#   STORE_OP_GET              get, get_range, get_stream
#   STORE_OP_PUT              put, conditional_put, compare_and_swap,
#                             put_stream
#   STORE_OP_DELETE           delete
#   STORE_OP_DELETE_IF_MATCH  delete_if_match
#   STORE_OP_CREATE_UPLOAD    create_upload
#   STORE_OP_UPLOAD_PART      upload_part
#   STORE_OP_COMPLETE_UPLOAD  complete_upload
#   STORE_OP_ABORT_UPLOAD     abort_upload
#   STORE_OP_COPY             copy_object (the key is the destination)
#
# `coalesce_policy` and `clone` reach no store and are never counted.
# =============================================================================

comptime STORE_OP_HEAD = UInt8(1)
comptime STORE_OP_LIST = UInt8(2)
comptime STORE_OP_GET = UInt8(3)
comptime STORE_OP_PUT = UInt8(4)
comptime STORE_OP_DELETE = UInt8(5)
comptime STORE_OP_DELETE_IF_MATCH = UInt8(6)
comptime STORE_OP_CREATE_UPLOAD = UInt8(7)
comptime STORE_OP_UPLOAD_PART = UInt8(8)
comptime STORE_OP_COMPLETE_UPLOAD = UInt8(9)
comptime STORE_OP_ABORT_UPLOAD = UInt8(10)
comptime STORE_OP_COPY = UInt8(11)

comptime STORE_OP_SLOTS = 12
"""The length of a table indexed by kind (index 0 is no kind)."""


def store_op_name(op: UInt8) -> String:
    """The name of a kind, for messages; `unknown` for a value that is none."""
    if op == STORE_OP_HEAD:
        return "head"
    if op == STORE_OP_LIST:
        return "list"
    if op == STORE_OP_GET:
        return "get"
    if op == STORE_OP_PUT:
        return "put"
    if op == STORE_OP_DELETE:
        return "delete"
    if op == STORE_OP_DELETE_IF_MATCH:
        return "delete_if_match"
    if op == STORE_OP_CREATE_UPLOAD:
        return "create_upload"
    if op == STORE_OP_UPLOAD_PART:
        return "upload_part"
    if op == STORE_OP_COMPLETE_UPLOAD:
        return "complete_upload"
    if op == STORE_OP_ABORT_UPLOAD:
        return "abort_upload"
    if op == STORE_OP_COPY:
        return "copy"
    return "unknown"


def check_store_op(op: UInt8) raises:
    """Refuse a value that is no kind, naming it."""
    if op < STORE_OP_HEAD or op > STORE_OP_COPY:
        raise Error("not a store call kind: " + String(Int(op)))
