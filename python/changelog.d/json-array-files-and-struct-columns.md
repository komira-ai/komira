- **JSON files that are one array of records, and nested objects.**
  `komira.read_json(path, *, orient=None, lines=False)` reads a file that is one JSON array of
  records, `[{...}, {...}]`, as pandas does with `lines=False`, and a file of one object per line
  with `lines=True`; a file of the other kind is refused by name (`UnsupportedOperation`), and
  an `orient` other than `"records"` is refused. SQL `read_json(path, format='auto')` takes
  `'array'`, `'newline_delimited'` or `'auto'` (a file whose first non-blank byte is `[` is an
  array). A record's nested object reads as a struct column whose fields are inferred, one level
  deep, and `s.field` and `unnest(s)` in a SELECT list read its fields as columns; a nested array,
  an object holding an object or an array, and a value that is an object in one record and
  something else in another are refused by name. An array of arrays or a malformed file is refused
  with a message naming the problem. `komira.pl.scan_ndjson` refuses an array file by name.
