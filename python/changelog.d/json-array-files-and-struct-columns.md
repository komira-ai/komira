- **JSON files that are one array of records, and nested objects.**
  `komira.read_json(path, *, orient=None, lines=False)` reads a file that is one JSON array of
  records, `[{...}, {...}]`, as pandas does with `lines=False`, and a file of one object per line
  with `lines=True`; a file of the other kind is refused by name (`UnsupportedOperation`), and
  an `orient` other than `"records"` is refused. A record's nested object reads as a struct
  column whose fields are inferred, one level deep; a nested array, an object holding an object
  or an array, and a value that is an object in one record and something else in another are
  refused by name. An array of arrays or a malformed file is refused with a message naming the
  problem. `komira.pl.scan_ndjson` refuses an array file by name.
- **Fields of a struct column.** `df["s"].struct.field("name")` (or a position,
  `.struct.field(0)`) is one field of each struct value, as pandas' `Series.struct.field`; in
  `komira.pl`, `col("s").struct.field("name")` (an `ExprStructNameSpace`) is the same, named by
  the field, and `lf.unnest("s")` replaces the struct column, in its place, by its fields. A field
  the struct does not have is refused, listing its fields.
