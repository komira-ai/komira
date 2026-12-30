# jsonl

JSON Lines (one JSON object per line) to and from Arrow record batches
(`arrow`), for the engine's JSON scan and its JSON writers.

- **Schema inference.** `infer_jsonl_schema(bytes)` reads every line once and
  returns one nullable field per key, in first-seen order, typed by a lattice
  (int64 and float64 promote to float64; a key seen only as `null` is
  `NULL`). An object value infers a STRUCT column: its fields are the union of
  the keys seen across the records, in first-seen order, each typed by the same
  lattice (a field null in every record reads as `STRING` NULLs), all nullable; a null or absent
  struct leaves the column a STRUCT. Only one level is inferred. Refused, each
  naming the column (and field) and the byte offset: an array value (LIST is
  not inferred), an object inside the object, a struct column that only ever
  held `{}` (the fields are unknown; DuckDB reads it as a MAP), a field typed
  differently across records (`col.field`), and a column that is an object in
  one record and a scalar in another. To read those, pass an explicit schema.
  `infer_jsonl_schema_parallel` does the same over partitions and gives the
  same schema, struct fields included.
- **A JSON array of records.** `json_text_is_array(bytes)` is true when the
  first byte after whitespace (and an optional byte order mark) is `[`.
  `json_array_to_lines(bytes)` turns `[{...},{...}]` into the JSON Lines the
  rest of the package reads (element N is line N; a record spread over several
  lines becomes one line; `[]` gives no line). It refuses, with a message
  starting `json array: `, a text that is not an array, an element that is not
  an object (an array of arrays, a scalar), a missing element or comma, an
  array or element the file ends inside of, a raw line break inside a string,
  and content after the closing `]`.
- **Reading.** `jsonl.columnar_materializer.materialize_jsonl_to_batch(bytes,
  schema)` builds a `RecordBatch` for the schema. The input is validated whole
  before any row is built: every line must be blank (skipped) or one JSON object
  (RFC 8259), and an error names the line (`jsonl: line N: ...`). A key
  the schema reads may appear once per object; keys the schema does not read
  are skipped. A JSON `null` reads NULL inside a nested value too: a list
  element, a struct member (and a member missing from its object), a map
  value. A list, struct or map column refuses a number or literal other than
  `null`. A DECIMAL128 column reads a JSON number or a string, an exponent
  included (`1e2`), truncating digits past its scale. The parallel and streaming readers (`read_jsonl_streamed_to_batches`)
  treat a newline inside a JSON string as part of the string, not a line end.
- **Writing.** `jsonl.json_writer` writes a batch as JSON Lines
  (`write_batch_jsonl_direct`, `write_batch_jsonl_fused`) or as a pretty JSON
  array (`write_batch_json_pretty`), with the cell writers (`write_i64_dec`,
  `write_f64_dtoa`, `write_string_escaped`, `write_date32`, ...) on their own.
  `write_f64_dtoa` writes a non-finite float as `null`, and so do the batch
  and row writers in a nullable column; NaN or +-Inf in a non-nullable column
  is refused with an error that names the column, the row and the value.
- **Records.** `JsonCompatible` is the trait a struct implements to be one JSON
  object (`to_json`, `from_json`); `write_record` appends one as a line and
  `parse_record` reads one back.

The SIMD structural index and the `json_extract` kernel are in
`json_index`, not here.

## Examples

Infer a schema, then read the lines into columns:

```mojo module
from std.testing import assert_equal, assert_true
from arrow.arrow_types import ArrowType
from jsonl import infer_jsonl_schema
from jsonl.columnar_materializer import materialize_jsonl_to_batch


def main() raises:
    var text = String(
        '{"id":1,"price":9,"name":"pen","ok":true}\n'
        '{"id":2,"price":2.5,"name":"ink","ok":false}\n'
        '\n'
        '{"id":3,"price":4,"name":null,"ok":true}\n'
    )
    var schema = infer_jsonl_schema(text.as_bytes())
    assert_equal(schema.num_columns(), 4)
    assert_equal(String(schema.field_name(1)), "price")
    assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(1) == ArrowType.FLOAT64)  # 9 and 2.5 promote
    assert_true(schema.field_arrow_type(2) == ArrowType.STRING)
    assert_true(schema.field_arrow_type(3) == ArrowType.BOOL)

    var batch = materialize_jsonl_to_batch(text.as_bytes(), schema^)
    assert_equal(batch.num_rows(), 3)  # the blank line is skipped
    ref prices = batch.column_at(1)
    assert_equal(prices.as_primitive[DType.float64]().get(1), 2.5)
    ref names = batch.column_at(2)
    assert_equal(names.as_string().get(0), "pen")
    assert_true(names.as_string().is_null(2))
```

An object value reads as a struct column, and a file that is one array of
records reads like the JSON Lines of the same records:

```mojo module
from std.testing import assert_equal, assert_true
from arrow.arrow_types import ArrowType
from jsonl import infer_jsonl_schema, json_array_to_lines, json_text_is_array
from jsonl.columnar_materializer import materialize_jsonl_to_batch


def main() raises:
    var text = String(
        '[{"id":1,"user":{"name":"ana","age":30}},\n'
        ' {"id":2,"user":{"name":"bo"}},\n'
        ' {"id":3,"user":null}]\n'
    )
    assert_true(json_text_is_array(text.as_bytes()))
    var lines = json_array_to_lines(text.as_bytes())
    var schema = infer_jsonl_schema(Span(lines))
    assert_true(schema.field_arrow_type(1) == ArrowType.STRUCT)
    var user = schema.field_at(1)
    assert_equal(user.child_name(0), "name")
    assert_equal(user.child_name(1), "age")
    assert_true(user.child_arrow_type(1) == ArrowType.INT64)

    var batch = materialize_jsonl_to_batch(Span(lines), schema^)
    var users = batch.column_at(1).as_struct()
    assert_true(users.is_null(2))  # the null struct reads NULL
    assert_true(users.child_at(1).is_null_at(1))  # no "age" for "bo"
```

A line that is not one JSON object is refused, naming the line, before any row
is built:

```mojo module
from std.testing import assert_true
from jsonl import infer_jsonl_schema
from jsonl.columnar_materializer import materialize_jsonl_to_batch


def main() raises:
    var good = String('{"a":1}\n')
    var bad = String('{"a":1}\n{"a":2}\n[3]\n')
    var message = String()
    try:
        _ = materialize_jsonl_to_batch(bad.as_bytes(), infer_jsonl_schema(good.as_bytes()))
    except e:
        message = String(e)
    assert_true("line 3:" in message, message)
    assert_true("not a JSON object" in message, message)
```

Write a batch back out as JSON Lines, and escape a string cell on its own:

```mojo module
from std.testing import assert_equal
from jsonl import infer_jsonl_schema
from jsonl.columnar_materializer import materialize_jsonl_to_batch
from jsonl.json_writer import write_batch_jsonl_direct, write_string_escaped


def main() raises:
    var text = String('{"id":1,"tag":"a"}\n{"id":2,"tag":null}\n')
    var batch = materialize_jsonl_to_batch(text.as_bytes(), infer_jsonl_schema(text.as_bytes()))
    var out = List[UInt8]()
    write_batch_jsonl_direct(out, batch)
    assert_equal(String(unsafe_from_utf8=out), text)

    var cell = List[UInt8]()
    write_string_escaped(cell, "say \"hi\"\n")
    assert_equal(String(unsafe_from_utf8=cell), "\"say \\\"hi\\\"\\n\"")
```
