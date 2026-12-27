"""`Series.struct` (komira/_accessors.py, komira/_series.py) with no libkomira:
a frame of `komira.read_json` over a session stand-in that answers the JSON
binding the engine makes for records with a nested object (`id` int64, `user`
a struct of `name` string and `age` int64). Checked:

- `s.struct.field(name)` and `s.struct.field(position)` build the plan's
  `StructField` over the column, with the field's type;
- assigned as columns, the fields flatten the struct: the encoded plan's
  output schema is the fields, and the plan reaches the session only at the
  terminal;
- a field the struct does not have, a position out of range and an argument
  of another type are refused by class and full message;
- `.struct` is missing on a Series of another type, with the accessor's
  message, and a stale Series is refused.

    test_series_struct.py
"""

import os
import sys
import tempfile

import komira
from komira import Session
from komira._accessors import StructMethods
from komira._errors import UnsupportedOperation
from komira._ops import ColRef, StructField
from komira._plan import encode_plan
from komira._plan._wire import arrow_id, field, pb, vocab

PATH = os.path.join(tempfile.gettempdir(), "series_struct_test_input.json")


def json_binding():
    """The JSON `WireScanBinding` bytes of records with a nested object."""
    user = field("user", arrow_id("struct"), True)
    user.child_names.extend(["name", "age"])
    user.child_type_ids.extend([arrow_id("string"), arrow_id("int64")])
    user.child_nullables.extend([True, True])
    binding = pb.WireScanBinding(
        kind_name="json",
        variant_tag=vocab.SOURCE_VARIANT_JSON,
        orientation=vocab.SOURCE_KIND_ROW,
        schema=pb.WireSchema(fields=[field("id", arrow_id("int64"), True), user]),
    )
    return binding.SerializeToString()


class JsonSession(Session):
    """A session that answers `_json_binding` and records the plans it runs."""

    def __init__(self):
        self.plans = []

    def _json_binding(self, path):
        return json_binding()

    def _plan_stream(self, plan, progress=None):
        self.plans.append(plan)
        return object()


def frame():
    session = JsonSession()
    return komira.read_json(PATH, lines=True, session=session), session


def refuses(call, cls, message):
    try:
        call()
    except BaseException as e:  # the type is checked exactly below
        text = e.args[0] if isinstance(e, KeyError) else str(e)
        assert type(e) is cls and text == message, (type(e), text)
        return
    raise AssertionError("the call raised nothing")


def test_field_by_name_and_by_position_builds_a_struct_field_of_the_fields_type():
    df, _ = frame()
    user = df["user"]
    assert user.dtype == "struct"
    assert type(user.struct) is StructMethods
    for arg, name, dtype in (("name", "name", "string"), ("age", "age", "int64"), (0, "name", "string"),
                             (1, "age", "int64"), (-1, "age", "int64"), (-2, "name", "string")):
        got = user.struct.field(arg)
        assert got._node == StructField(ColRef("user"), name), (arg, got._node)
        assert got.dtype == dtype, (arg, got.dtype)


def test_assigned_fields_flatten_the_struct_and_the_plan_runs_only_at_the_terminal():
    df, session = frame()
    flat = df.assign(name=df["user"].struct.field("name"), age=df["user"].struct.field("age")).drop(
        columns="user"
    )
    assert flat.columns == ["id", "name", "age"]
    assert flat.dtypes == {"id": "int64", "name": "string", "age": "int64"}
    assert session.plans == []
    plan = encode_plan(flat._plan, flat._sources).plan
    assert [f.name for f in plan.output_schema.fields] == ["id", "name", "age"]
    assert [f.arrow_type_id for f in plan.output_schema.fields] == [
        arrow_id("int64"),
        arrow_id("string"),
        arrow_id("int64"),
    ]
    flat.materialize()
    assert len(session.plans) == 1


def test_a_field_the_struct_lacks_a_position_out_of_range_and_another_argument_are_refused():
    df, _ = frame()
    methods = df["user"].struct
    refuses(lambda: methods.field("email"), KeyError, "the struct has no field named 'email'; its fields are: name, age")
    refuses(lambda: methods.field("Name"), KeyError, "the struct has no field named 'Name'; its fields are: name, age")
    for position in (2, -3):
        refuses(
            lambda: methods.field(position),
            IndexError,
            f".struct.field({position}) is out of range: the struct has 2 fields: name, age",
        )
    for arg, kind in ((True, "bool"), (1.0, "float"), (["name"], "list"), (None, "NoneType")):
        refuses(lambda: methods.field(arg), TypeError, f".struct.field() takes a field name or position, not {kind}")


def test_struct_is_missing_on_a_series_of_another_type_with_the_accessors_message():
    df, _ = frame()
    ids = df["id"]
    assert not hasattr(ids, "struct")
    try:
        ids.struct
    except AttributeError as e:
        assert str(e) == "Can only use .struct accessor with struct values, not int64", str(e)
        assert e.name == "struct", e.name
    else:
        raise AssertionError("ids.struct raised nothing")
    refuses(lambda: StructMethods(ids), TypeError, "an accessor is taken from a Series: s.str, s.dt or s.struct")
    assert dir(df["user"].struct) == ["field"]


def test_a_series_taken_before_a_column_was_set_is_refused_by_struct_and_its_field():
    df, _ = frame()
    user = df["user"]
    methods = user.struct
    df["x"] = df["id"]
    stale = (
        'this Series was taken from its frame before df["name"] = ... replaced the frame\'s columns: '
        "take it from the frame again"
    )
    refuses(lambda: user.struct, UnsupportedOperation, stale)
    refuses(lambda: methods.field("name"), UnsupportedOperation, stale)


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("series struct: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
    sys.exit(0)
