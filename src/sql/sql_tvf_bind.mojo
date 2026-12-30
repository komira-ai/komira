# =============================================================================
# sql/sql_tvf_bind.mojo
#   Bind-time schema resolution for the FOOTERLESS table-valued functions.
# =============================================================================
#
# `read_parquet('p')` binds off the file's own footer, so the binder needs
# nothing from the SQL text and nothing from this module. `read_csv('p', ...)`,
# `read_json('p', ...)` and `read_orc('p')` bind through
# `file_binding.file_sources`, which infers a CSV or JSON file's schema over a
# bounded prefix, reads an ORC file's footer, and builds one lazy source per
# file; that module's note says how. This module turns those sources into the
# relation's scan leaf. `read_avro('p')` is here too: an OCF carries its schema
# in the container header, and its leaf has the same shape as the CSV and JSONL
# leaves.
#
# THE READ DOES NOT HAPPEN AT BIND TIME. The binder emits the LAZY scan leaf
# (`SOURCE_KIND_ROW`, declared by the source kind), and every byte of decode
# happens when the plan is materialized.
#
# A CSV OR JSON NAME MAY BE A PATTERN. `file_binding.matched_files` lists the
# files it matches, sorted; the relation is the UNION ALL of one scan leaf per
# file, every leaf at the merged schema. One file is one leaf with no union.
# `read_avro` and `read_orc` take one file.
# =============================================================================

from arrow_ipc.chunked_read import read_chunked
from arrow.schema import Schema
from byte_buffer.file_identity import FileIdentity
from file_binding.file_sources import (
    csv_file_sources,
    csv_files_schema,
    json_file_sources,
    json_files_bind,
    json_files_schema,
    orc_file_source,
    orc_file_schema,
)
from file_binding.matched_files import (
    CSV_GLOB_NO_MATCH,
    JSON_GLOB_NO_MATCH,
    matched_files,
)
from plan_ir.logical_plan import LogicalPlan
from scan_source.avro_source import AvroSource
from scan_source.source_variant import SourceVariant
from avro import decode_ocf_header, ResolutionTable

from .sql_ast import FromRelation, TVF_CSV, TVF_AVRO, TVF_ORC
from .sql_catalog import scan_of_sources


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
            matched_files(path, CSV_GLOB_NO_MATCH), rel.tvf_opts
        )
    if rel.tvf_kind == TVF_AVRO:
        return avro_tvf_schema(path)
    if rel.tvf_kind == TVF_ORC:
        return orc_file_schema(path)
    return json_files_schema(
        matched_files(path, JSON_GLOB_NO_MATCH), rel.tvf_opts.json_format
    )


def tvf_relation_scan(imm rel: FromRelation) raises -> LogicalPlan:
    """The LAZY scan leaf of a non-footer TVF relation (CSV / JSONL / AVRO /
    ORC), or, for a CSV or JSON pattern matching several files, the UNION
    ALL of one leaf per file in sorted order (see the module note).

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
        var files = matched_files(path, CSV_GLOB_NO_MATCH)
        var schema = csv_files_schema(files, rel.tvf_opts)
        return _scan_of(csv_file_sources(files, schema, rel.tvf_opts), schema)
    var jfiles = matched_files(path, JSON_GLOB_NO_MATCH)
    var jbound = json_files_bind(jfiles, rel.tvf_opts.json_format)
    var jschema = jbound.schema.copy()
    return _scan_of(json_file_sources(jfiles, jbound), jschema)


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
    """The LAZY scan leaf of `read_orc('path')`: `orc_file_source` through
    `scan_from_source`, at the source's footer schema."""
    var source = orc_file_source(path)
    var schema = source.schema()
    return LogicalPlan.scan_from_source(source^, schema^)
