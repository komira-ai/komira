"""The types a LazyFrame's expressions are typed by, as komira's Python
frames type them (python/komira/pl/_types.py), and the refusals of a verb.

The engine computes a CASE (fill_null, when) only in Int64, Float64 or String,
every branch of exactly that type: a CASE is computed in its work type, each
branch cast to it, and cast once to polars' type when that is Int32 or
Float32. An Int or Float64 literal is "dynamic", as in polars: it takes the
type of the column beside it.
"""

from komira_error import ARGUMENT_INVALID, EXPRESSION_UNSUPPORTED, KomiraError, Stage
from plan_proto.plan import WireField

# The Arrow type ids of WireField (the engine's ArrowType tags). A numeric
# type's DType code is its Arrow type id.
comptime ARROW_BOOL: UInt32 = 1
comptime ARROW_INT32: UInt32 = 4
comptime ARROW_INT64: UInt32 = 5
comptime ARROW_UINT32: UInt32 = 8
comptime ARROW_FLOAT32: UInt32 = 11
comptime ARROW_FLOAT64: UInt32 = 12
comptime ARROW_STRING: UInt32 = 13
comptime ARROW_DATE32: UInt32 = 15
comptime ARROW_TIMESTAMP: UInt32 = 17
comptime ARROW_TIMESTAMP_S: UInt32 = 22
comptime ARROW_TIMESTAMP_NS: UInt32 = 25
comptime ARROW_LARGE_STRING: UInt32 = 26
comptime ARROW_DURATION_S: UInt32 = 34
comptime ARROW_DURATION_NS: UInt32 = 37


def invalid(message: String) -> KomiraError:
    """An argument no frame takes (ARGUMENT_INVALID, at stage SETUP)."""
    return KomiraError(Stage.SETUP, message, code=String(ARGUMENT_INVALID))


def unsupported(message: String) -> KomiraError:
    """What komira builds no plan for (EXPRESSION_UNSUPPORTED, at BIND)."""
    return KomiraError(Stage.BIND, message, code=String(EXPRESSION_UNSUPPORTED))


def type_name(f: WireField) -> String:
    """The polars name of a field's type, for a refusal."""
    if f.arrow_type_id == ARROW_BOOL:
        return "Boolean"
    if f.arrow_type_id == ARROW_INT64:
        return "Int64"
    if f.arrow_type_id == ARROW_FLOAT64:
        return "Float64"
    if f.arrow_type_id == ARROW_STRING or f.arrow_type_id == ARROW_LARGE_STRING:
        return "String"
    return String("Arrow type ") + String(f.arrow_type_id)


def arrow_name(arrow: UInt32) -> String:
    """The Arrow name of a type, as komira's Python frames write it in a
    refusal."""
    var names: List[String] = [
        "null", "bool", "int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "float16",
        "float32", "float64", "string", "binary", "date32", "date64",
    ]
    if Int(arrow) < len(names):
        return names[Int(arrow)]
    if arrow == ARROW_TIMESTAMP:
        return "timestamp"
    if is_timestamp(arrow):
        var units: List[String] = ["s", "ms", "us", "ns"]
        return "timestamp_" + units[Int(arrow - ARROW_TIMESTAMP_S)]
    if arrow == ARROW_LARGE_STRING:
        return "large_string"
    if is_duration(arrow):
        var units: List[String] = ["s", "ms", "us", "ns"]
        return "duration_" + units[Int(arrow - ARROW_DURATION_S)]
    return String("arrow type ") + String(arrow)


# The kinds a branch of fill_null or when has, as komira's Python frames type
# them: an Int or Float64 literal is "dynamic" and takes the type of the column
# beside it, and a NULL takes any type; anything else is its Arrow type.
comptime DYN_INT: UInt32 = 1000
comptime DYN_FLOAT: UInt32 = 1001
comptime DYN_NULL: UInt32 = 1002


def is_string(arrow: UInt32) -> Bool:
    return arrow == ARROW_STRING or arrow == ARROW_LARGE_STRING


def is_timestamp(arrow: UInt32) -> Bool:
    """Whether `arrow` is a Datetime: a timestamp of any unit."""
    return arrow == ARROW_TIMESTAMP or (arrow >= ARROW_TIMESTAMP_S and arrow <= ARROW_TIMESTAMP_NS)


def is_duration(arrow: UInt32) -> Bool:
    """Whether `arrow` is a Duration: a duration of any unit."""
    return arrow >= ARROW_DURATION_S and arrow <= ARROW_DURATION_NS


def is_num4(arrow: UInt32) -> Bool:
    return arrow == ARROW_INT32 or arrow == ARROW_INT64 or arrow == ARROW_FLOAT32 or arrow == ARROW_FLOAT64


def numeric(k: UInt32) -> Bool:
    return is_num4(k) or k == DYN_INT or k == DYN_FLOAT


def case_types(kinds: List[UInt32], verb_name: String) raises KomiraError -> Tuple[UInt32, UInt32]:
    """(the type the engine computes in, polars' type of the answer) of an
    expression whose branches have the kinds `kinds`: strings are a string,
    numbers polars' common type, computed as Int64 or Float64; a NULL branch
    takes the others' type."""
    var present = List[UInt32]()
    for k in kinds:
        if k != DYN_NULL:
            present.append(k)
    if len(present) == 0:
        raise unsupported(verb_name + ": every branch is null; give one branch a value")
    var strings = 0
    var numbers = 0
    for k in present:
        if is_string(k):
            strings += 1
        elif numeric(k):
            numbers += 1
    if strings == len(present):
        return (ARROW_STRING, ARROW_STRING)
    if strings > 0 and strings + numbers == len(present):
        raise unsupported(verb_name + ": the branches mix strings and numbers; cast them to one type first")
    for k in present:
        if not numeric(k):
            raise unsupported(
                verb_name + ": a branch of type " + arrow_name(k)
                + " is not supported yet; the branches must be numbers (int32, int64, float32, float64) or strings"
            )
    var int32 = False
    var int64 = False
    var float32 = False
    var float64 = False
    var dyn_float = False
    for k in present:
        int32 = int32 or k == ARROW_INT32
        int64 = int64 or k == ARROW_INT64
        float32 = float32 or k == ARROW_FLOAT32
        float64 = float64 or k == ARROW_FLOAT64
        dyn_float = dyn_float or k == DYN_FLOAT
    var final: UInt32
    if float64:
        final = ARROW_FLOAT64
    elif float32:
        final = ARROW_FLOAT64 if int32 or int64 else ARROW_FLOAT32
    elif dyn_float:
        final = ARROW_FLOAT64
    elif int64:
        final = ARROW_INT64
    else:
        final = ARROW_INT32
    var work = ARROW_FLOAT64 if final == ARROW_FLOAT32 or final == ARROW_FLOAT64 else ARROW_INT64
    return (work, final)


def dtype_of(name: String) raises KomiraError -> UInt32:
    """The Arrow type of the dtype name `name`, one of the names komira's
    Python frames take."""
    var known: List[String] = [
        "bool", "float32", "float64", "int16", "int32", "int64", "int8", "string", "uint16", "uint32", "uint64", "uint8",
    ]
    var arrows: List[UInt32] = [1, 11, 12, 3, 4, 5, 2, 13, 7, 8, 9, 6]
    for i in range(len(known)):
        if known[i] == name:
            return arrows[i]
    var names = String("")
    for i in range(len(known)):
        names += (", " if i > 0 else "") + known[i]
    raise unsupported("cast: the dtype '" + name + "' is not supported; use one of: " + names)


