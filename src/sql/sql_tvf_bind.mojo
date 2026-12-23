# =============================================================================
# sql/sql_tvf_bind.mojo
#   Bind-time schema resolution for the FOOTERLESS table-valued functions.
# =============================================================================
#
# `read_parquet('p')` binds off the file's own footer, so the binder needs
# nothing from the SQL text and nothing from this module. `read_csv('p', ...)`
# and `read_json('p', ...)` have no footer: a CSV file's entire self-description
# is its header LINE, and a JSONL file has none at all. This module infers their
# schemas at bind time and builds the scan leaf. `read_avro('p')` is here too:
# an OCF carries its schema in the container header, and its leaf has the same
# shape as the CSV and JSONL leaves. `read_orc('p')` is here as well: an ORC
# file carries its schema in its footer, so the bind reads the footer (no
# stripe is opened, no row decoded) and the leaf is the lazy ORC source.
#
# THREE PROPERTIES THIS FILE IS BUILT AROUND
# ==========================================
#
# 1. THE READ DOES NOT HAPPEN AT BIND TIME. An eager read here would decode the
#    whole file into a RecordBatch before the plan runs. So the binder emits
#    the LAZY scan leaf (`SOURCE_KIND_ROW`, declared by the source kind), and
#    every byte of decode happens when the plan is materialized.
#
#    What bind time DOES pay is a bounded prefix: `read_csv_bytes_to_schema`
#    caps itself at a 256 KiB newline-snapped prefix, and the JSONL inferrer is
#    given one explicitly here. For an UNCOMPRESSED path the slurp is an mmap
#    (`read_chunked`), so only the pages the inferrer touches are ever faulted
#    in — deliberately NOT `read_text_source_to_heap_buffer`, whose
#    `realign_to[64]` copies the WHOLE file. A COMPRESSED path has no bounded
#    form: the whole-file codecs decompress everything before any line is
#    visible, so `.csv.gz` pays a full decompress per bind.
#
# 2. `all_varchar=true` IS HONORED, AND IT COSTS NOTHING TO HONOR. DuckDB's
#    option skips type inference and hands back VARCHAR columns. The schema
#    this binder stamps on the scan leaf is what the row reader parses each cell
#    AS (the reader takes each column's dtype from the leaf's schema), so making
#    every field STRING here is sufficient — no reader flag, no second
#    inference mode. Ignoring the option would return the same rows with
#    different TYPES.
#
# 3. AN OPTION IS EITHER HONORED OR REFUSED, NEVER DROPPED. The SQL parser
#    owns the option allowlist. By the time a `TvfOptions` reaches this file
#    every option in the text has been either recorded, proven neutral, or
#    raised on.
#
# 4. A CSV OR JSON LINES NAME MAY BE A PATTERN. `sql_tvf_files.tvf_files` lists
#    the files it matches, sorted; each is inferred, the schemas merge into one
#    (`merge_csv_schema` / `merge_json_schema`), and the relation is the UNION
#    ALL of one scan leaf per file, every leaf at the merged schema. One file is
#    one leaf with no union. `read_avro` takes one file.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow_ipc.chunked_read import read_chunked
from byte_buffer.file_identity import FileIdentity
from plan_ir.logical_plan import LogicalPlan
from scan_source.avro_source import AvroSource
from scan_source.csv_source import CsvSource
from scan_source.json_source import JsonSource
from scan_source.orc_source import OrcSource
from scan_source.source_variant import SourceVariant
from avro import decode_ocf_header, ResolutionTable
from orc import OrcSchema, is_acid_schema, read_orc_bytes_schema, read_orc_tail
from csv.csv_options import CsvReadOptions, QUOTE_STYLE_TAG_RFC4180
from csv.reader import read_csv_bytes_to_schema_dynamic
from jsonl.schema_inference import infer_jsonl_schema
from parquet_codec.text_decompress import (
    is_compressed_text_path, read_text_source_to_heap_buffer,
)

from .sql_ast import FromRelation, TvfOptions, TVF_CSV, TVF_JSON, TVF_AVRO, TVF_ORC
from .sql_bind_parquet import path_has_glob
from .sql_catalog import scan_of_sources
from .sql_tvf_files import (
    CSV_GLOB_NO_MATCH, JSON_GLOB_NO_MATCH, merge_csv_schema,
    merge_json_schema, tvf_files,
)


# Bytes of JSONL prefix handed to the record-shape inferrer (256 KiB, the same
# bound the CSV inferrer caps itself at), snapped back to the last complete line
# so a truncated record never reaches inference.
comptime _JSONL_SCHEMA_SAMPLE_PREFIX_BYTES: Int = 256 * 1024


def _csv_read_options(imm opts: TvfOptions) raises -> CsvReadOptions:
    """`TvfOptions` -> the CSV chassis' own options. Only the two fields that
    change what the header/sample inference SEES are threaded; `all_varchar` is
    applied to the resulting schema instead (see the module note).

    `tvf_relation_scan` stamps the same `delimiter` and `has_header` on the
    `CsvSource` of the scan leaf, so the reader parses the file with the dialect
    the schema was inferred under. A `|`-delimited file bound with the default
    dialect would infer ONE column named `id|amt|name`; a header-less file read
    with `has_header` True would lose its first row to the header."""
    var o = CsvReadOptions()
    o.quote_style_tag = QUOTE_STYLE_TAG_RFC4180
    o.has_header = opts.has_header
    o.delimiter = opts.delimiter
    return o^


def _all_varchar_schema(imm inferred: Schema) raises -> Schema:
    """The same column NAMES, every column typed STRING — the `all_varchar=true`
    schema. Nullability is preserved from the inferred field so an empty cell
    still reads as NULL."""
    var sb = SchemaBuilder()
    for i in range(inferred.num_columns()):
        var f = inferred.field_at_unchecked(i)
        sb.add_field(Field(f.name, ArrowType.STRING, f.nullable))
    return sb.build()


def csv_tvf_schema(path: String, imm opts: TvfOptions) raises -> Schema:
    """Infer the schema of a `read_csv('path', ...)` relation.

    Reads a bounded prefix ONLY. An uncompressed path is mmap'd (pages are
    faulted in on touch); a compressed one is fully decompressed first, because
    the whole-file codecs offer no bounded form."""
    var o = _csv_read_options(opts)
    var inferred: Schema
    if is_compressed_text_path(path):
        var buf = read_text_source_to_heap_buffer(path)
        var span = buf.view_range_ro(0, buf.len()).into_span()
        inferred = read_csv_bytes_to_schema_dynamic(span, o)
        _ = buf^
    else:
        var mbuf = read_chunked(path)
        var mspan = mbuf.view_range_ro(0, mbuf.len()).into_span()
        inferred = read_csv_bytes_to_schema_dynamic(mspan, o)
        _ = mbuf^
    if inferred.num_columns() == 0:
        raise Error(
            "SQL bind error: read_csv('" + path + "') inferred ZERO columns —"
            + " the file is empty, or its header row could not be scanned"
        )
    if opts.all_varchar:
        return _all_varchar_schema(inferred)
    return inferred^


def _jsonl_prefix_end(imm span: Span[UInt8, _]) -> Int:
    """The end offset of the inference prefix: at most
    `_JSONL_SCHEMA_SAMPLE_PREFIX_BYTES`, snapped back to the last newline so the
    final record in the sample is complete."""
    var n = len(span)
    if n <= _JSONL_SCHEMA_SAMPLE_PREFIX_BYTES:
        return n
    var snap = _JSONL_SCHEMA_SAMPLE_PREFIX_BYTES
    while snap > 0 and span[snap - 1] != UInt8(0x0A):
        snap = snap - 1
    if snap > 0:
        return snap
    return _JSONL_SCHEMA_SAMPLE_PREFIX_BYTES


def json_tvf_schema(path: String) raises -> Schema:
    """Infer the schema of a `read_json('path', format='newline_delimited')`
    relation from a bounded leading-record prefix."""
    var inferred: Schema
    if is_compressed_text_path(path):
        var buf = read_text_source_to_heap_buffer(path)
        var full = buf.view_range_ro(0, buf.len()).into_span()
        inferred = infer_jsonl_schema(full[0:_jsonl_prefix_end(full)])
        _ = buf^
    else:
        var mbuf = read_chunked(path)
        var mfull = mbuf.view_range_ro(0, mbuf.len()).into_span()
        inferred = infer_jsonl_schema(mfull[0:_jsonl_prefix_end(mfull)])
        _ = mbuf^
    if inferred.num_columns() == 0:
        raise Error(
            "SQL bind error: read_json('" + path + "') inferred ZERO columns —"
            + " the file is empty, or its leading records are not"
            + " newline-delimited JSON objects"
        )
    return inferred^


def avro_tvf_schema(path: String) raises -> Schema:
    """The bind-time schema of `read_avro('path')`, read from the OCF CONTAINER
    HEADER — no row decode, no inference, no sampling.

    The derivation is `read_chunked -> decode_ocf_header -> parse_schema ->
    ResolutionTable.identity(..).out_schema`. `read_chunked` maps the file
    (mmap) rather than reading it, so only the leading header pages are
    touched: bind pays an mmap plus a few page faults, not a copy of the file.

    ⛔ A NON-RECORD ROOT IS REFUSED: `ResolutionTable.identity` raises on an
    OCF whose writer schema root is not a record.

    ⛔ ONE LOCAL FILE. A path holding a glob character (`*`, `?`, `[`) or a
    URL scheme (`://`) is refused by name before any file is opened: DuckDB
    reads those as several files or a remote object, which this reader does
    not, and a glob must never be read as a file of that literal name."""
    if "*" in path or "?" in path or "[" in path:
        raise Error(
            "SQL not supported: read_avro('" + path + "') names a glob;"
            + " read_avro reads one local file, not a glob or a list of files"
        )
    if "://" in path:
        raise Error(
            "SQL not supported: read_avro('" + path + "') names a URL;"
            + " read_avro reads one local file"
        )
    var src_buf = read_chunked(path)
    var full = src_buf.view_range_ro(0, src_buf.len()).into_span()
    var header = decode_ocf_header(full)
    var avro_schema = header.parse_schema()
    var table = ResolutionTable.identity(avro_schema)
    return table.out_schema.copy()


def _orc_column_is_readable(t: ArrowType) -> Bool:
    """`t` is one of the Arrow types a `read_orc` column may have: BOOLEAN,
    TINYINT, SMALLINT, INTEGER, BIGINT, FLOAT, DOUBLE, VARCHAR and DATE in
    DuckDB's names."""
    return (
        t == ArrowType.BOOL
        or t == ArrowType.INT8
        or t == ArrowType.INT16
        or t == ArrowType.INT32
        or t == ArrowType.INT64
        or t == ArrowType.FLOAT32
        or t == ArrowType.FLOAT64
        or t == ArrowType.STRING
        or t == ArrowType.DATE32
    )


def orc_tvf_schema(path: String) raises -> Schema:
    """The bind-time schema of `read_orc('path')`, read from the ORC FOOTER —
    no stripe is opened and no row is decoded.

    The derivation is `read_chunked -> read_orc_bytes_schema`, the schema the
    ORC reader itself returns: the file's columns in file order, each nullable.
    `read_chunked` maps the file, so bind touches only the tail pages.

    ⛔ A GLOB PATH IS REFUSED BY NAME: DuckDB's orc extension reads globs, this
    reads one file. ⛔ A FILE THAT CANNOT BE READ (missing, empty, not ORC) is
    refused naming the path. ⛔ A COLUMN WHOSE TYPE IS NOT ONE OF THE NINE THE
    SCAN DELIVERS (a struct, list, timestamp, decimal, binary ...) is refused
    naming the path, the column and the type, so no query binds over a column
    the source cannot hand back. ⛔ A HIVE ACID FILE is refused by name: its
    columns are the lifted `row.*` struct's, which the reader decodes only
    whole, never by column. ⛔ A FILE OF NO COLUMN, and a file that names two
    columns alike (as SQL resolves names, ignoring case), are refused naming
    the path: the first answers nothing a query can name, the second would
    leave one of the two columns unreachable."""
    if path_has_glob(path):
        raise Error(
            "SQL not supported: read_orc('" + path + "') names a glob; read_orc"
            + " reads one file. Name the file."
        )
    var schema: Schema
    var acid: Bool
    try:
        var buf = read_chunked(path)
        var span = buf.view_range_ro(0, buf.len()).into_span()
        schema = read_orc_bytes_schema(span)
        acid = is_acid_schema(
            OrcSchema.from_types(read_orc_tail(span).footer.types.copy())
        )
        _ = buf^
    except e:
        raise Error(
            "SQL bind error: read_orc('" + path
            + "') cannot read the file's footer: " + String(e)
        )
    if acid:
        raise Error(
            "SQL not supported: read_orc('" + path + "') is a Hive ACID file;"
            + " read_orc reads plain ORC files"
        )
    if schema.num_columns() == 0:
        raise Error(
            "SQL not supported: read_orc('" + path + "') holds no column"
        )
    for i in range(schema.num_columns()):
        for j in range(i):
            if schema.field_name(i).lower() == schema.field_name(j).lower():
                raise Error(
                    "SQL not supported: read_orc('" + path + "'): column '"
                    + schema.field_name(i) + "' appears twice"
                )
    for i in range(schema.num_columns()):
        if not _orc_column_is_readable(schema.field_arrow_type(i)):
            raise Error(
                "SQL not supported: read_orc('" + path + "'): column '"
                + schema.field_name(i) + "' is "
                + String(schema.field_arrow_type(i))
                + "; read_orc reads BOOLEAN, TINYINT, SMALLINT, INTEGER,"
                + " BIGINT, FLOAT, DOUBLE, VARCHAR and DATE columns"
            )
    return schema^


def csv_files_schema(files: List[String], imm opts: TvfOptions) raises -> Schema:
    """The one schema the CSV `files` (in this order, at least one) read at:
    each file's `csv_tvf_schema`, merged in file order (`merge_csv_schema`)."""
    var merged = csv_tvf_schema(files[0], opts)
    for i in range(1, len(files)):
        merged = merge_csv_schema(
            merged, files[0], csv_tvf_schema(files[i], opts), files[i]
        )
    return merged^


def json_files_schema(files: List[String]) raises -> Schema:
    """The one schema the JSON Lines `files` (in this order, at least one) read
    at: each file's `json_tvf_schema`, merged in file order
    (`merge_json_schema`)."""
    var merged = json_tvf_schema(files[0])
    for i in range(1, len(files)):
        merged = merge_json_schema(
            merged, files[0], json_tvf_schema(files[i]), files[i]
        )
    return merged^


def csv_file_sources(
    files: List[String], schema: Schema, imm opts: TvfOptions
) raises -> List[SourceVariant]:
    """One `CsvSource` per file of `files`, in order, each read at `schema`
    with the dialect of `opts` and pinned to its own mtime (a failed stat pins
    0, the honest "no pin")."""
    var o = _csv_read_options(opts)
    var out = List[SourceVariant]()
    for i in range(len(files)):
        out.append(
            SourceVariant(
                CsvSource(
                    String(files[i]),
                    schema.copy(),
                    mtime_ns=UInt64(FileIdentity.stat_path(files[i]).mtime_ns),
                    quote_style_tag=Int(o.quote_style_tag),
                    delimiter=o.delimiter,
                    has_header=o.has_header,
                )
            )
        )
    return out^


def json_file_sources(
    files: List[String], schema: Schema
) -> List[SourceVariant]:
    """One `JsonSource` per file of `files`, in order, each read at `schema`
    and pinned to its own mtime."""
    var out = List[SourceVariant]()
    for i in range(len(files)):
        out.append(
            SourceVariant(
                JsonSource(
                    String(files[i]),
                    schema.copy(),
                    mtime_ns=UInt64(FileIdentity.stat_path(files[i]).mtime_ns),
                )
            )
        )
    return out^


def _scan_of(
    var sources: List[SourceVariant], schema: Schema
) raises -> LogicalPlan:
    """The scan of the first of `sources`, or the UNION ALL of all of them."""
    var first = sources.pop(0)
    return scan_of_sources(first, sources, schema)


def tvf_relation_schema(imm rel: FromRelation) raises -> Schema:
    """The bind-time schema of a non-footer TVF relation (CSV / JSONL / AVRO / ORC).

    Avro is in this set because of the LEAF IT LOWERS TO (`SOURCE_KIND_ROW`),
    not because it lacks a self-describing schema — an OCF carries one in its
    container header. The CSV/JSONL arms infer; the avro and orc arms READ (the
    container header, the file footer)."""
    var path = rel.tvf_path.value()
    if rel.tvf_kind == TVF_CSV:
        return csv_files_schema(
            tvf_files(path, CSV_GLOB_NO_MATCH), rel.tvf_opts
        )
    if rel.tvf_kind == TVF_AVRO:
        return avro_tvf_schema(path)
    if rel.tvf_kind == TVF_ORC:
        return orc_tvf_schema(path)
    return json_files_schema(tvf_files(path, JSON_GLOB_NO_MATCH))


def tvf_relation_scan(imm rel: FromRelation) raises -> LogicalPlan:
    """The LAZY scan leaf of a non-footer TVF relation (CSV / JSONL / AVRO /
    ORC), or, for a CSV or JSONL pattern matching several files, the UNION
    ALL of one leaf per file in sorted order (see the module note, item 4).

    EVERY arm builds a binding-backed `SourceVariant` and go through
    `scan_from_source`. Each carries `source_kind == SOURCE_KIND_ROW`, DECLARED
    by its kind (`komira.csv` / `komira.json` / `komira.avro` / `komira.orc`) rather than
    threaded by this caller.

    ⚠ THE CSV ARM CALLS `scan_from_source` DIRECTLY AND NOT
    `LogicalPlan.scan(path, SOURCE_CSV, schema)`. It has DIALECT OPTIONS to
    carry, and the positional factory's signature has nowhere to put them: it
    would build a `CsvSource` with the DEFAULT delimiter and header flag, so
    `read_csv('f', delim='|')` and `read_csv('f')` would produce two different
    SCHEMAS with one plan-compile cache key — a silent wrong ANSWER: the second
    query would be served the first one's compiled plan. `has_header` is the
    sharper of the two — it decides whether row 0 is DATA, so the row COUNT
    differs.

    ⚠ EVERY ARM STATS THE FILE FOR ITS MTIME (`FileIdentity.stat_path`). The
    source kinds declare SNAPSHOT_PINNED with the mtime AS the token, so a
    leaf built with `mtime_ns=0` claims a pin it does not have. Never raises — a
    failed stat yields 0, which is the honest "no pin available"."""
    var path = rel.tvf_path.value()
    if rel.tvf_kind == TVF_AVRO:
        return _avro_tvf_scan(path)
    if rel.tvf_kind == TVF_ORC:
        return _orc_tvf_scan(path)
    if rel.tvf_kind == TVF_CSV:
        var files = tvf_files(path, CSV_GLOB_NO_MATCH)
        var schema = csv_files_schema(files, rel.tvf_opts)
        return _scan_of(csv_file_sources(files, schema, rel.tvf_opts), schema)
    var jfiles = tvf_files(path, JSON_GLOB_NO_MATCH)
    var jschema = json_files_schema(jfiles)
    return _scan_of(json_file_sources(jfiles, jschema), jschema)


def _avro_tvf_scan(path: String) raises -> LogicalPlan:
    """The LAZY `SOURCE_KIND_ROW` scan leaf of `read_avro('path')`.

    Same shape as the CSV/JSONL arms above: a binding-backed `SourceVariant`
    through `scan_from_source`, with `komira.avro` DECLARING
    `orientation = ROW` rather than this caller threading it.

    It stats the file for its mtime, as the CSV and JSONL arms do:
    `avro_scan_descriptor()` declares `snapshot_policy=SNAPSHOT_PINNED`, and
    `AvroSource.fingerprint()` folds the mtime, so a leaf built with
    `mtime_ns=0` would claim a snapshot pin it does not hold, and two reads of
    the SAME path across a REWRITE would share a plan-compile cache key."""
    var schema = avro_tvf_schema(path)
    var av = AvroSource(
        String(path),
        schema.copy(),
        mtime_ns=UInt64(FileIdentity.stat_path(String(path)).mtime_ns),
    )
    return LogicalPlan.scan_from_source(SourceVariant(av^), schema^)


def _orc_tvf_scan(path: String) raises -> LogicalPlan:
    """The LAZY scan leaf of `read_orc('path')`: a binding-backed `SourceVariant`
    (`komira.orc`) through `scan_from_source`, carrying the footer schema and
    the file's mtime (the source folds the mtime into its identity, so two reads
    of one path across a rewrite are two different sources)."""
    var schema = orc_tvf_schema(path)
    var os = OrcSource(
        String(path),
        schema.copy(),
        List[Int](),
        mtime_ns=UInt64(FileIdentity.stat_path(String(path)).mtime_ns),
    )
    return LogicalPlan.scan_from_source(SourceVariant(os^), schema^)
