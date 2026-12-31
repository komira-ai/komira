# =============================================================================
# file_binding/parquet_footer_reader.mojo
#   The Parquet footer reads a binding needs, as a trait its caller
#   implements, and the glob test of a path.
# =============================================================================
#
# A binding that reads a `read_parquet('path')` relation, or the null counts
# of a Parquet file, opens no file itself: it asks a `ParquetFooterReader`
# its caller supplies. The SQL binder takes one (`sql.sql_bind_parquet`
# collects the facts it reads), and `parquet_footers.ParquetFooters` is the
# engine's, over the one footer cache. An `iceberg_scan('path', ...)`
# relation is asked of the same reader, since the table's files are Parquet
# files its metadata names.
# =============================================================================

from arrow.schema import Schema
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant


trait ParquetFooterReader:
    """The parquet footer reads a binding needs, implemented by the caller."""

    def footer_schema(self, path: String) raises -> Schema:
        """The schema of the parquet file at `path`."""
        ...

    def column_null_count(self, path: String, column: String) raises -> Optional[Int]:
        """The number of NULLs in `column` of the parquet file at `path`, summed
        over every row group; None when some row group records no count."""
        ...

    def parquet_relation(
        self, path: String, hive_partitioning: UInt8
    ) raises -> ParquetSource:
        """The source a `read_parquet(path)` relation scans: the files `path`
        names (a file or a glob, listed and sorted) and their Hive partition
        columns per `hive_partitioning` (a `HIVE_PARTITIONING_*` mode)."""
        ...

    def iceberg_relation(
        self,
        path: String,
        allow_moved_paths: Bool,
        snapshot_id: Optional[Int64],
    ) raises -> SourceVariant:
        """The source an `iceberg_scan(path, ...)` relation scans: the Iceberg
        table at `path` (a `*.metadata.json` file, or a table directory),
        pinned to snapshot `snapshot_id` or, when None, the current one, with
        stored file paths rewritten under the table's root when
        `allow_moved_paths`. The source's own schema is the relation's schema.

        A reader that does not read Iceberg tables need not override this: the
        default refuses by name."""
        raise Error(
            "SQL bind error: iceberg_scan('" + path + "') needs a binder that"
            " reads Iceberg tables"
        )


def path_has_glob(path: String) -> Bool:
    """`path` holds a glob character (`*`, `?` or `[`)."""
    return path.find("*").or_else(-1) >= 0 or path.find("?").or_else(-1) >= 0 or path.find("[").or_else(-1) >= 0
