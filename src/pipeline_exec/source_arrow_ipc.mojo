# =============================================================================
# source_arrow_ipc -- SOURCE_ARROW_IPC, one local Arrow IPC file read as morsels
# =============================================================================
#
# `build_arrow_ipc_source` reads the Arrow IPC file the spec names and serves
# its columns as a `BatchSource`. The file is the File format (the `ARROW1`
# magic and a footer); an Arrow IPC stream is refused. The reader
# (`op_sources.arrow_file_reader_mmap`) maps the file, decodes each record
# batch the footer lists (an LZ4_FRAME or ZSTD body is decompressed, a
# dictionary-encoded string column is expanded to a string column) and gives one
# batch per footer block, so the batches are served by one cursor and never
# concatenated.
#
# The schema is the plan's. For each column the spec names, the file's column
# of that name must have the same type and timezone, else the file changed
# after the plan was bound and the run is refused, naming the column and both
# types; the file is never read at another type. The output batches hold the
# spec's columns in the spec's order (the columns are shared with the decoded
# batch, not copied), so a column of the file the spec leaves out is dropped and
# the file's own column order does not matter. A file of no row is one empty
# batch at the spec's schema; a spec of no column (what a count(*) reads) gives
# a batch of no column that counts the file's rows.
# A file's large_string column is read under a column bound as string (the
# bind serves large_utf8 as string): it is narrowed to 32-bit offsets, and a
# batch whose data does not fit them is refused. A spec that names a
# large_string or large_binary column is refused by name: the engine's cut of a
# batch into morsels has no arm for the type. Any failure names the file.

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.record_batch import RecordBatchBuilder
from arrow.schema import RecordBatch, Schema
from column_kernels.compiler_helpers import empty_batch_like_schema
from containers.slab import Slab
from op_sources.arrow_file_reader_mmap import (
    decode_arrow_ipc_file_path_mmap_chunked,
)
from op_sources.ipc_dict_cache import IpcDictCache
from physical_plan.physical_plan import SourceSpecPod

from .source_batch import BatchSource


def _type_text(ref schema: Schema, i: Int) -> String:
    """The type of column `i` as a message spells it: the Arrow name, and a
    timestamp's timezone when it has one."""
    var out = String(schema.field_arrow_type(i))
    var tz = schema.field_tz(i)
    if tz.byte_length() > 0:
        out += " with timezone '" + tz + "'"
    return out^


def _file_column_of(
    ref file: Schema, ref spec: Schema, i: Int
) raises -> Int:
    """The index in `file` of the column the spec's column `i` names, once its
    type and timezone are checked to be the bound ones."""
    var name = spec.field_name(i)
    for j in range(file.num_columns()):
        if file.field_name(j) != name:
            continue
        var file_type = file.field_arrow_type(j)
        var spec_type = spec.field_arrow_type(i)
        var narrowed = (
            file_type == ArrowType.LARGE_STRING
            and spec_type == ArrowType.STRING
        )
        if (
            file_type != spec_type and not narrowed
        ) or file.field_tz(j) != spec.field_tz(i):
            raise Error(
                "column '"
                + name
                + "' was bound as "
                + _type_text(spec, i)
                + " but the file holds it as "
                + _type_text(file, j)
                + " (the file changed after the plan was bound)"
            )
        return j
    raise Error(
        "the file has no column '"
        + name
        + "' (the file changed after the plan was bound)"
    )


def _refuse_what_morsels_cannot_cut(ref spec: Schema) raises:
    """A column the engine cannot cut into morsels is refused by name before the
    file is read: the cut of a large_string or large_binary column has no arm
    (`morsel.split_record_batch`), so it would fail at the first morsel."""
    for i in range(spec.num_columns()):
        var t = spec.field_arrow_type(i)
        if t == ArrowType.LARGE_STRING or t == ArrowType.LARGE_BINARY:
            raise Error(
                "column '"
                + spec.field_name(i)
                + "' is "
                + String(t)
                + ", which the engine cannot cut into morsels yet"
            )


def _spec_batches(
    ref spec: SourceSpecPod, var file_batches: Slab[RecordBatch]
) raises -> Slab[RecordBatch]:
    """`file_batches` cut down to the spec's columns, in the spec's order."""
    ref want = spec.arrow_ipc_schema
    var ncols = want.num_columns()
    var rows = 0
    for b in range(len(file_batches)):
        rows += file_batches[b].num_rows()
    var out = Slab[RecordBatch]()
    # The reader gives one batch at least: a file of no record batch is one
    # empty batch at the footer's schema.
    var at = List[Int]()
    for i in range(ncols):
        at.append(_file_column_of(file_batches[0].schema, want, i))
    if rows == 0:
        out.append(empty_batch_like_schema(want))
        return out^
    if ncols == 0:
        out.append(RecordBatch.count_only(rows))
        return out^
    for b in range(len(file_batches)):
        ref batch = file_batches[b]
        var builder = RecordBatchBuilder.with_capacity(ncols)
        for i in range(ncols):
            if batch.schema.field_arrow_type(at[i]) == ArrowType.LARGE_STRING:
                # Bound as string: narrowed to 32-bit offsets, refused by
                # name when the batch's data does not fit them.
                builder.add_column(
                    Column.from_string(batch.column_as_string(at[i]))
                )
            else:
                builder.add_column(batch.column_at(at[i]).share())
        out.append(builder.build(want.copy()))
    return out^


def build_arrow_ipc_source(
    ref spec: SourceSpecPod, morsel_rows: Int
) raises -> BatchSource:
    """The morsels of the Arrow IPC file `spec` names, read at its schema."""
    if spec.arrow_ipc_path == "":
        raise Error("pipeline_exec: an Arrow IPC source names no path")
    var batches: Slab[RecordBatch]
    try:
        _refuse_what_morsels_cannot_cut(spec.arrow_ipc_schema)
        var cache = IpcDictCache()
        batches = _spec_batches(
            spec,
            decode_arrow_ipc_file_path_mmap_chunked(
                spec.arrow_ipc_path, cache
            ),
        )
    except e:
        raise Error(
            "pipeline_exec: the Arrow IPC file '"
            + spec.arrow_ipc_path
            + "' cannot be read: "
            + String(e)
        )
    return BatchSource(batches^, morsel_rows)
