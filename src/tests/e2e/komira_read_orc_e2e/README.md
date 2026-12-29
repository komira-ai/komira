# komira_read_orc_e2e

Test-only. `read_orc('path')` run by the published libkomira over local ORC
files, read by value. The test binds the SQL text in its own process and loads
the library when it runs (`komira_sql_door`), so it compiles none of the engine.
Nothing depends on this package, and it ships nothing.

`tests/test_read_orc_sql.mojo` reads the six files pyarrow's ORC C++ writer
wrote (kept in `komira_formats_e2e` beside the script that generated them)
through the library and checks every value and NULL against the generator's
rules: each codec, three stripes, a projection in query order, filters,
`count(*)`, a grouped aggregate, the other column types (a file it writes),
and each refusal by name. The BUCK file lists what each test proves.
