# =============================================================================
# parquet_footers -- ParquetFooters: the binder's footer reader over the cache
# =============================================================================
#
# `ParquetFooters` implements `file_binding.ParquetFooterReader` over a
# `FooterCache`:
#
#   * `footer_schema(path)`: the Arrow schema of the file's flat footer schema.
#     A glob path is refused by name (it reads one file; `parquet_relation`
#     reads a glob).
#   * `parquet_relation(path, hive_partitioning)`: the `ParquetSource` a
#     `read_parquet(path)` relation scans, over the files `path` names
#     (`parquet_files.resolve_parquet_source`).
#   * `iceberg_relation(path, allow_moved_paths, snapshot_id)`: the source an
#     `iceberg_scan(path, ...)` relation scans, resolved from the table's
#     metadata (`iceberg_scan.table_ref`): a binding that names the metadata
#     file, the snapshot it is pinned to and the table's columns. It reads the
#     metadata file only (no footer, so nothing is cached), and the manifests
#     are read when the scan is lowered.
#   * `column_null_count(path, column)`: the column's null count summed over
#     every row group, or None when the file has no such column or any row
#     group records no count. Never a partial sum: one row group without a
#     count makes the answer unknown, which keeps the binder's run-time NULL
#     checks.
#
# Registering a file as a table of a SQL catalog, and checking a registered
# schema against its files, are `sql_parquet_catalog`'s.
# =============================================================================

from arrow.schema import Schema
from file_binding.parquet_footer_reader import ParquetFooterReader, path_has_glob
from parquet_api.metadata import RowGroup
from iceberg_scan.table_ref import iceberg_scan_binding, resolve_iceberg_table
from scan_source.source_variant import SourceVariant
from scan_source.parquet_source import ParquetSource

from parquet_footers.footer_cache import FooterCache, footer_error
from parquet_footers.parquet_files import resolve_parquet_source


comptime CHANGED_REASON = (
    "the file was replaced after its footer was read; the footer held is not"
    " the file's now (invalidate the path to read it again)"
)


def _chunk_of(rg: RowGroup, name: String) -> Int:
    """The column chunk of the top-level leaf `name` in `rg`, or -1."""
    for c in range(len(rg.columns)):
        ref path = rg.columns[c].meta_data.path_in_schema
        if len(path) == 1 and path[0] == name:
            return c
    return -1


struct ParquetFooters(ParquetFooterReader, Copyable, Movable):
    """The footer reader `bind_statement` takes, over a shared `FooterCache`.
    A copy reads the same cache."""

    var _cache: FooterCache

    def __init__(out self):
        self._cache = FooterCache()

    def __init__(out self, var cache: FooterCache):
        self._cache = cache^

    def cache(self) -> FooterCache:
        """A handle on the cache this reader reads, to build lowering's inputs
        from (`lowering_facts`) or to hold in an engine context."""
        return self._cache.copy()

    def _refuse_if_changed(self, path: String) raises:
        """Refuse a file replaced since its footer was read: the footer held
        is a version the file no longer has."""
        if self._cache.changed_since_read(path):
            raise Error(footer_error(path, CHANGED_REASON))

    def footer_schema(self, path: String) raises -> Schema:
        if path_has_glob(path):
            raise Error(
                footer_error(
                    path,
                    "a glob path reads more than one file; name one file",
                )
            )
        _ = self._cache.footer(path)
        self._refuse_if_changed(path)
        var summary = self._cache.summary(path)
        return summary.take_schema()

    def parquet_relation(
        self, path: String, hive_partitioning: UInt8
    ) raises -> ParquetSource:
        return resolve_parquet_source(self, path, hive_partitioning, False)

    def iceberg_relation(
        self,
        path: String,
        allow_moved_paths: Bool,
        snapshot_id: Optional[Int64],
    ) raises -> SourceVariant:
        return SourceVariant.from_binding(
            iceberg_scan_binding(
                resolve_iceberg_table(path, allow_moved_paths, snapshot_id)
            )
        )

    def column_null_count(
        self, path: String, column: String
    ) raises -> Optional[Int]:
        var meta = self._cache.footer(path)
        self._refuse_if_changed(path)
        ref md = meta[]
        var total = 0
        for r in range(len(md.row_groups)):
            ref rg = md.row_groups[r]
            var c = _chunk_of(rg, column)
            if c < 0:
                return None
            ref stats = rg.columns[c].meta_data.statistics
            if not stats:
                return None
            ref nulls = stats.value().null_count
            if not nulls:
                return None
            total += nulls.value()
        return total
