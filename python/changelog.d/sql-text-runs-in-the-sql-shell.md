- **SQL text runs in the SQL shell.** The package runs frames only: `Session.sql`,
  `Session.register_parquet`, `register_csv`, `register_json`, `register` and `add_sql_binding` are
  removed, and so are `komira.ParseError` and `komira.BindError`. A program that calls one raises
  `AttributeError`. A refusal of the engine at its parse or bind step is now a `KomiraError`, with the
  same message, `code` and `step`. Read a file with a frame reader (`komira.read_parquet`, `read_csv`,
  `read_json`, `read_feather`, `read_orc`, or `komira.pl`'s `scan_parquet`, `scan_csv`, `scan_ndjson`),
  an object-store location by giving its `komira.files(...)` source to `read_parquet` or
  `scan_parquet`, and run SQL text with the SQL shell, `komira-sql`, a program of its own
  ([src/sql_shell](https://github.com/komira-ai/komira/blob/main/src/sql_shell/README.md#the-program)).
