# =============================================================================
# sql/sql_tvf_options.mojo
#   The table-function reader kinds, the `TvfOptions` a `read_*` call carries,
#   and the path classifiers of the `FROM '<path>'` replacement scan.
# =============================================================================
#
# Split out of `sql_ast.mojo` and `sql_parser.mojo`; both import these names
# back, so `from sql.sql_ast import TvfOptions, TVF_PARQUET` keeps working.
# This module imports nothing from the SQL front end, so there is no cycle;
# it imports the options themselves from `file_binding.read_options`.
# =============================================================================

comptime TVF_NONE: UInt8 = 0
comptime TVF_PARQUET: UInt8 = 1
comptime TVF_CSV: UInt8 = 2
comptime TVF_JSON: UInt8 = 3
# `read_avro` (2026-09-14). AVRO IS THE THIRD SCHEMA-CARRYING SHAPE and it sits
# on the PARQUET side of the split the `sql_ast` module note draws, not the CSV/JSON
# side: an OCF carries its writer schema as JSON in the CONTAINER HEADER, so the
# bind reads the file rather than inferring over a prefix, and `TvfOptions` is
# left at its defaults for this kind — there is no dialect to steer. It is
# nonetheless routed through `sql_tvf_bind` and not through the parquet arm,
# because the leaf it builds is `SOURCE_KIND_ROW` (`komira.avro` DECLARES
# `orientation = ROW`), i.e. the same footerless-TVF lowering CSV and JSONL get.
#
# ⛔ THE TYPE ENVELOPE IS NARROWER THAN THE FORMAT, AND THAT IS NOT A PARSER
# BUG. An Avro TIMESTAMP_*/DATE64/narrow-int column is unreadable through the
# SDK leaf today, and today's bench fixtures never present one. READ OFF THE
# FIXTURE'S OWN OCF HEADER, 2026-09-14 -- all 21 fields of
# `bench/data/omni/avro/lineitem_*.avro` are `["null", long|double|string]`:
# no logical type, no `int`, no decimal, and the three date columns
# (`l_shipdate`/`l_commitdate`/`l_receiptdate`) are plain `long`.
#   ⚠ THE USUAL TELLING OF THIS IS WRONG IN A WAY THAT MATTERS.
# `bench/data/gen_omni_lineitem.sh:543-547` does carry a
# date/timestamp/decimal -> Avro `string` coercion, but it is NOT what produced
# these files: a coerced date would be `string`, and these are `long`, i.e. the
# source columns were ALREADY integral. So the coercion is a standing hazard for
# a FUTURE fixture, not the reason this one is readable. Either way the envelope
# is UNTESTED by the corpus: a `read_avro` over a file that really does carry a
# logical type raises at bind or decodes wrong, and nothing here would catch it.
comptime TVF_AVRO: UInt8 = 4
# `iceberg_scan` (DuckDB's iceberg extension spelling). The kind sits OUTSIDE
# the parquet-footer split too: `is_parquet_tvf_kind` is False for it, because
# no footer names its files. A table's metadata does, and the caller's
# `ParquetFooterReader.iceberg_relation` reads it before binding.
comptime TVF_ICEBERG: UInt8 = 5
# `read_orc`. An ORC file carries its schema in its FOOTER, so the bind reads the
# footer (no stripe is opened, no row decoded) and `TvfOptions` is left at its
# defaults: there is no dialect to steer. Like Avro it is outside the parquet
# footer split (`is_parquet_tvf_kind` is False), routed through `sql_tvf_bind`,
# and lowers to the ORC source (`SOURCE_ORC`) over one local file.
comptime TVF_ORC: UInt8 = 6

# The `hive_partitioning` and JSON `format` modes and the options struct are
# `file_binding.read_options`' (the library reads files with them too); SQL
# names the struct `TvfOptions`, the options of a `read_*` call.
from file_binding.read_options import (
    FileReadOptions,
    HIVE_PARTITIONING_AUTO,
    HIVE_PARTITIONING_OFF,
    HIVE_PARTITIONING_ON,
    JSON_FORMAT_ARRAY,
    JSON_FORMAT_AUTO,
    JSON_FORMAT_NEWLINE_DELIMITED,
)

comptime TvfOptions = FileReadOptions
"""The options of a `read_csv` / `read_json` / `read_parquet` /
`iceberg_scan` call: `file_binding.read_options.FileReadOptions`."""


def json_format_value(word: String) raises -> UInt8:
    """The `JSON_FORMAT_*` a `read_json(..., format='<word>')` names (any
    case), or a refusal naming the word and the formats there are."""
    var f = word.lower()
    if f == "newline_delimited" or f == "nd":
        return JSON_FORMAT_NEWLINE_DELIMITED
    if f == "array":
        return JSON_FORMAT_ARRAY
    if f == "auto":
        return JSON_FORMAT_AUTO
    raise Error(
        "SQL not supported: read_json format='" + f
        + "' — the formats are 'auto', 'array' and 'newline_delimited'"
    )

def _replacement_scan_kind(path: String) raises -> UInt8:
    """The TVF kind a `FROM '<path>'` replacement scan reads, by extension —
    or a refusal naming the extension. See `_Parser._parse_replacement_scan`."""
    var low = path.lower()
    if low.endswith(".parquet"):
        return TVF_PARQUET
    if low.endswith(".csv"):
        return TVF_CSV
    if low.endswith(".json") or low.endswith(".jsonl") or low.endswith(".ndjson"):
        return TVF_JSON
    raise Error(
        "SQL not supported: a replacement scan of `'" + path + "'` — this door"
        " maps a FROM-clause file path by its extension (.parquet, .csv, .json,"
        " .jsonl, .ndjson) and this one is none of them. Spell the reader"
        " explicitly (`read_parquet(...)` / `read_csv(...)` / `read_json(...)`)."
        " (DuckDB also sniffs `.tsv` and compressed suffixes; reading those as a"
        " plain comma-separated file would answer a different table.)"
    )


def _file_stem(path: String) -> String:
    """`dir/t1.parquet` -> `t1`: the name DuckDB gives a replacement-scan
    relation (MEASURED v1.5.3, `SELECT t1.k FROM 'rs/t1.parquet'`). Byte
    scan: `/` and `.` are ASCII, so a byte index is a character boundary."""
    var b = path.as_bytes()
    var start = 0
    for i in range(len(b)):
        if b[i] == UInt8(ord("/")):
            start = i + 1
    var stop = len(b)
    for i in range(start + 1, len(b)):
        if b[i] == UInt8(ord(".")):
            stop = i
    return String(unsafe_from_utf8=b[start:stop]).lower()


def hive_partitioning_value(on: Bool) -> UInt8:
    """The `TvfOptions.hive_partitioning` a `hive_partitioning = <bool>` option
    states: `true` is `HIVE_PARTITIONING_ON`, `false` is `HIVE_PARTITIONING_OFF`
    (no option written stays `HIVE_PARTITIONING_AUTO`)."""
    if on:
        return HIVE_PARTITIONING_ON
    return HIVE_PARTITIONING_OFF
