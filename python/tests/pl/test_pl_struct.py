"""komira.pl's struct access, `expr.struct.field(name)` and
`LazyFrame.unnest(...)`, as plans with no library.

Frames are `scan_ndjson` scans of a stand-in session that answers the JSON
binding the engine makes for records with a nested object (`id` int64,
`user` a struct of `name` string and `age` int64, `tag` string). Checked:

- `struct.field` is the plan's `StructField` over the expression, named by the
  field as polars names it, with the field's type, in `select` and
  `with_columns`, and renamed by `alias`;
- `unnest` replaces each named struct column, in its place, by its fields;
- the refusals by class and full message: a field the struct lacks, a field
  of an expression that is not a struct, a name that is not a str, `unnest` of
  a column that is not a struct or that the frame lacks, and a field named
  like another column of the result;
- `collect()` hands the session the plan bytes, and the frame's `schema`
  holds the fields as pyarrow types.

The test loads no library and is of the `pl/` family (python/tests/BUCK).

    test_pl_struct.py
"""

import os
import tempfile

import pyarrow as pa

import komira.pl as kpl
from komira import Session, UnsupportedOperation
from komira._ops import ColRef, Project, StructField
from komira._plan._wire import arrow_id, field, pb, vocab

PATH = os.path.join(tempfile.gettempdir(), "pl_struct_test_input.jsonl")


def json_binding(extra=()):
    """The JSON `WireScanBinding` bytes of records with a nested object, and
    the string columns `extra` after it."""
    user = field("user", arrow_id("struct"), True)
    user.child_names.extend(["name", "age"])
    user.child_type_ids.extend([arrow_id("string"), arrow_id("int64")])
    user.child_nullables.extend([True, True])
    fields = [field("id", arrow_id("int64"), True), user, field("tag", arrow_id("string"), True)]
    fields += [field(n, arrow_id("string"), True) for n in extra]
    binding = pb.WireScanBinding(
        kind_name="json",
        variant_tag=vocab.SOURCE_VARIANT_JSON,
        orientation=vocab.SOURCE_KIND_ROW,
        schema=pb.WireSchema(fields=fields),
    )
    return binding.SerializeToString()


class StandIn(Session):
    """A session with no library: the JSON binding answered, plans recorded."""

    def __init__(self, extra=()):
        self.extra = extra
        self.ran = []

    def _json_binding(self, path):
        return json_binding(self.extra)

    def _plan_stream(self, plan, progress=None):
        self.ran.append(plan)
        return "result"

    def close(self):
        pass


def frame(extra=()):
    session = StandIn(extra)
    return kpl.scan_ndjson(PATH, session=session), session


def refused(call, cls, message):
    try:
        call()
    except BaseException as e:  # the type is checked exactly below
        text = e.args[0] if isinstance(e, KeyError) else str(e)
        assert type(e) is cls and text == message, (type(e), text)
        return
    raise AssertionError("the call raised nothing")


def project_of(lf):
    assert isinstance(lf._plan, Project), lf._plan
    return lf._plan.items


def test_struct_field_is_a_struct_field_named_by_the_field():
    lf, _ = frame()
    out = lf.select("id", kpl.col("user").struct.field("name"), kpl.col("user").struct.field("age"))
    assert out.columns == ["id", "name", "age"]
    assert project_of(out) == (
        ("id", ColRef("id")),
        ("name", StructField(ColRef("user"), "name")),
        ("age", StructField(ColRef("user"), "age")),
    )
    assert out.schema == {"id": pa.int64(), "name": pa.string(), "age": pa.int64()}


def test_struct_field_in_with_columns_and_under_an_alias():
    lf, _ = frame()
    out = lf.with_columns(kpl.col("user").struct.field("name").alias("who"))
    assert out.columns == ["id", "user", "tag", "who"]
    assert project_of(out)[-1] == ("who", StructField(ColRef("user"), "name"))
    assert out.schema["who"] == pa.string()


def test_unnest_replaces_the_struct_column_in_place_by_its_fields():
    lf, _ = frame()
    for out in (lf.unnest("user"), lf.unnest(["user"])):
        assert out.columns == ["id", "name", "age", "tag"]
        assert project_of(out) == (
            ("id", ColRef("id")),
            ("name", StructField(ColRef("user"), "name")),
            ("age", StructField(ColRef("user"), "age")),
            ("tag", ColRef("tag")),
        )
        assert out.schema == {"id": pa.int64(), "name": pa.string(), "age": pa.int64(), "tag": pa.string()}


def test_struct_field_refusals():
    lf, _ = frame()
    refused(
        lambda: lf.select(kpl.col("user").struct.field("email")),
        KeyError,
        "the struct has no field named 'email'; its fields are: name, age",
    )
    refused(
        lambda: lf.select(kpl.col("tag").struct.field("name")),
        TypeError,
        "struct.field needs a struct expression, and this one is of type string",
    )
    refused(
        lambda: kpl.col("user").struct.field(1),
        TypeError,
        "struct.field: the name must be a str, not int",
    )
    refused(
        lambda: kpl.col("user").struct.json_decode,
        AttributeError,
        "'ExprStructNameSpace' object has no attribute 'json_decode'",
    )


def test_unnest_refusals():
    lf, _ = frame()
    refused(lambda: lf.unnest("tag"), TypeError, "unnest needs a struct column, and 'tag' is of type string")
    refused(lambda: lf.unnest(1), TypeError, "unnest takes column names, not int")
    refused(
        lambda: lf.unnest("nope"),
        KeyError,
        "no column named 'nope' in this frame; the frame's columns are: id, user, tag",
    )
    clash, _ = frame(extra=("name",))
    refused(
        lambda: clash.unnest("user"),
        UnsupportedOperation,
        "unnest: the column 'name' would appear twice; rename the column or the struct's field first",
    )


def test_collect_hands_the_session_plan_bytes():
    lf, session = frame()
    out = lf.unnest("user")
    assert session.ran == []
    assert out.collect() == "result"
    (plan,) = session.ran
    envelope = pb.WirePlanEnvelope()
    envelope.ParseFromString(plan)
    assert [f.name for f in envelope.plan.output_schema.fields] == ["id", "name", "age", "tag"]


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("pl_struct: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()
