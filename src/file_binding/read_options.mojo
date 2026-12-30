# =============================================================================
# file_binding/read_options.mojo
#   The options a file is read with: `FileReadOptions`, and the
#   `hive_partitioning` and JSON `format` modes it holds.
# =============================================================================
#
# SQL's `read_*` calls carry these options (`sql.sql_tvf_options` names them
# `TvfOptions`), and the library's CSV, JSON and Parquet calls build them from
# their arguments. This module imports nothing.
# =============================================================================

# `read_parquet(..., hive_partitioning = ...)`: AUTO (no option written) reads
# Hive `key=value` directories when every file of the relation has the same
# keys; ON is the same but refuses a file whose keys differ; OFF reads none.
comptime HIVE_PARTITIONING_AUTO: UInt8 = 0
comptime HIVE_PARTITIONING_ON: UInt8 = 1
comptime HIVE_PARTITIONING_OFF: UInt8 = 2

# `read_json(..., format = ...)`: AUTO (no option written, or 'auto') reads the
# file as one JSON array when its first non-whitespace byte is `[` and as
# newline-delimited records otherwise; NEWLINE_DELIMITED ('newline_delimited',
# 'nd') and ARRAY ('array') demand that shape and refuse a file of the other.
comptime JSON_FORMAT_AUTO: UInt8 = 0
comptime JSON_FORMAT_NEWLINE_DELIMITED: UInt8 = 1
comptime JSON_FORMAT_ARRAY: UInt8 = 2


struct FileReadOptions(Copyable, Movable):
    """The SEMANTICS-BEARING options of reading a CSV, JSON or Parquet file
    or an Iceberg table (SQL's `read_csv` / `read_json` / `read_parquet` /
    `iceberg_scan` options).

    Only options that change WHAT THE RESULT IS live here. An option that
    changes only HOW the result is computed (`parallel`, `auto_detect=true`)
    is accepted by the SQL parser and carries no field — it cannot alter a
    value, so honoring it is not a correctness matter. Every OTHER option
    raises at parse time (see the module note of `sql.sql_ast`).

    Fields:
        all_varchar:  DuckDB `all_varchar=true` — every column is VARCHAR, type
                      inference is skipped entirely. Honored by the binder,
                      which stamps an all-STRING schema on the scan leaf; the
                      row reader parses each cell per the leaf's DECLARED dtype,
                      so no reader change is needed for this to be real.
        has_header:   DuckDB `header=` (CSV). Default True — which is also
                      `CsvReadOptions`' default, and what every corpus fixture
                      is written with.
        delimiter:    DuckDB `delim=`/`sep=` (CSV), one byte. Default ','.
        skip:         DuckDB `skip=` (CSV), the number of raw lines to skip
                      at the start of the file, before the header. Default 0.
        hive_partitioning: DuckDB `hive_partitioning=` (`read_parquet`), one of
                      `HIVE_PARTITIONING_AUTO` (the default, no option
                      written), `_ON` or `_OFF`. Honored by the footer reader
                      that resolves the relation's files.
        allow_moved_paths: DuckDB `allow_moved_paths=` (`iceberg_scan`).
                      Default False. Honored by the reader that resolves the
                      table (`ParquetFooterReader.iceberg_relation`).
        snapshot_from_id: DuckDB `snapshot_from_id=` (`iceberg_scan`), the
                      snapshot to read instead of the current one. Default
                      None. Honored by the same reader.
        json_format:  DuckDB `format=` (`read_json`), one of `JSON_FORMAT_AUTO`
                      (the default, no option written, or 'auto'),
                      `JSON_FORMAT_NEWLINE_DELIMITED` or `JSON_FORMAT_ARRAY`.
                      Honored by `json_file_schema`, which checks it against
                      the file's first character.
    """

    var all_varchar: Bool
    var has_header: Bool
    var delimiter: UInt8
    var skip: Int
    var hive_partitioning: UInt8
    var allow_moved_paths: Bool
    var snapshot_from_id: Optional[Int64]
    var json_format: UInt8

    def __init__(out self):
        self.all_varchar = False
        self.has_header = True
        self.delimiter = UInt8(ord(","))
        self.skip = 0
        self.hive_partitioning = HIVE_PARTITIONING_AUTO
        self.allow_moved_paths = False
        self.snapshot_from_id = None
        self.json_format = JSON_FORMAT_AUTO
