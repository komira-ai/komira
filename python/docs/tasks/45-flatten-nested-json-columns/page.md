# How do I flatten nested JSON into columns?

Read the file with `komira.read_json`: a record's nested object is a struct column. `df["s"].struct.field("name")` takes one field out as a column, as pandas' `Series.struct.field`, and in `komira.pl` `col("s").struct.field("name")` does the same and `lf.unnest("s")` replaces the struct column by one column per field, as polars does.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The struct column keeps every record: an object that is null or absent in a record, and a field the object lacks, read as NULL in the flat columns, and a null or absent object is None in the dicts Arrow returns. The fields are the keys seen in any record, in the order first seen; an integer in one record and a float in another is a DOUBLE field.
- `.struct.field` takes a field's name or its position among the fields (`field(0)` is `name` here). A field the struct does not have raises `KeyError`, listing the fields it has; `.struct` on a column that is not a struct raises `AttributeError`.
- `struct.field` in `komira.pl` names its column by the field; rename it with `alias`. `unnest` keeps the other columns in their places, and refuses a column that is not a struct, or a field named like another column.
- `komira.pl.scan_ndjson` reads one object per line, so the polars-shaped part writes the same records as JSON Lines; `komira.read_json` reads both forms.
- Only one level of nesting is read: an object inside a nested object, a list (an array value) anywhere in a record, and an object in one record against a plain value in another are refused by name when the file is read. pandas' `json_normalize` is not in komira.
- Lists and deeper nesting are tracked by komira-ai/komira#2515.

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14, partial)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I split a string column into several columns?](../44-split-string-column-columns/page.md) (rank 44, partial)
