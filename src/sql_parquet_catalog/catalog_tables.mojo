# =============================================================================
# sql_parquet_catalog -- Parquet tables of a SQL catalog over the footer cache
# =============================================================================
#
# `register_parquet_table` takes a table's files and schema from the path at
# registration (a file, a glob or a directory), and `check_catalog_table`
# checks every file of the table with `check_registered_schema`, which
# refuses, by table, file and column, a registered schema that disagrees with a
# file. The comparison is
# exact: names and order, Arrow type, decimal precision and scale, time zone,
# and nullability in both directions (a nullable column registered not null is
# unsafe; a not-null column registered nullable is refused too, so a registered
# schema is the file's schema and nothing looser).
#
# `add_catalog_scan` and `add_catalog_table_scan` append the lowering facts of
# a scan of a catalog table (`parquet_footers.lowering_facts`), after checking
# the table's files against its registered schema, so a scan is never lowered
# on facts of a file the plan was not bound to.
#
# They read the footers through `parquet_footers.ParquetFooters`, the reader
# the binder took, so the footer a statement was bound against is the footer
# each check and each fact reads.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.schema import Schema
from file_binding.read_options import HIVE_PARTITIONING_AUTO
from lowering.lowered_plan import LoweringInputs
from parquet_footers.lowering_facts import add_parquet_files_scan
from parquet_footers.parquet_files import resolve_parquet_source
from parquet_footers.parquet_footers import ParquetFooters
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SOURCE_VARIANT_PARQUET
from sql.sql_catalog import SqlCatalog


def check_registered_schema(
    table: String, path: String, registered: Schema, footers: ParquetFooters
) raises:
    """Refuse `registered` when it is not the schema of the file `path`: a
    different number of columns, or a column whose name, type or nullability
    differs. The error names the table, the file and the first difference.

    Raises:
        Error naming the file when its footer cannot be read, or the
        difference when the schemas disagree.
    """
    var actual = footers.footer_schema(path)
    var head = (
        "parquet table '" + table + "': the registered schema does not match '"
        + path + "': "
    )
    if registered.num_columns() != actual.num_columns():
        raise Error(
            head
            + "registered "
            + String(registered.num_columns())
            + " columns, the file has "
            + String(actual.num_columns())
        )
    for i in range(registered.num_columns()):
        var rn = registered.field_name(i)
        var an = actual.field_name(i)
        if rn != an:
            raise Error(
                head + "column " + String(i) + " is registered as '" + rn
                + "', the file has '" + an + "'"
            )
        if registered.field_arrow_type(i) != actual.field_arrow_type(i):
            raise Error(
                head + "column '" + rn + "' is registered as "
                + String(registered.field_arrow_type(i)) + ", the file has "
                + String(actual.field_arrow_type(i))
            )
        if (
            registered.field_arrow_type(i) == ArrowType.DECIMAL128
            and (
                registered.field_decimal_precision(i)
                != actual.field_decimal_precision(i)
                or registered.field_decimal_scale(i)
                != actual.field_decimal_scale(i)
            )
        ):
            raise Error(
                head + "column '" + rn + "' is registered as decimal("
                + String(registered.field_decimal_precision(i)) + ", "
                + String(registered.field_decimal_scale(i))
                + "), the file has decimal("
                + String(actual.field_decimal_precision(i)) + ", "
                + String(actual.field_decimal_scale(i)) + ")"
            )
        if registered.field_tz(i) != actual.field_tz(i):
            raise Error(
                head + "column '" + rn + "' is registered with time zone '"
                + registered.field_tz(i) + "', the file has '"
                + actual.field_tz(i) + "'"
            )
        if registered.field_nullable(i) != actual.field_nullable(i):
            raise Error(
                head + "column '" + rn + "' is registered "
                + ("nullable" if registered.field_nullable(i) else "not null")
                + ", the file has it "
                + ("nullable" if actual.field_nullable(i) else "not null")
            )


def register_parquet_table(
    mut catalog: SqlCatalog, name: String, path: String, footers: ParquetFooters
) raises:
    """Register `path` as table `name`: a file, a glob or a directory (every
    `.parquet` file under it). The files are listed now, checked against the
    first file's schema, and Hive partition columns are detected. Nothing is
    registered when a footer does not read or the files disagree."""
    var source = resolve_parquet_source(
        footers, path, HIVE_PARTITIONING_AUTO, True
    )
    catalog.add_parquet_source(name, source^)


def check_catalog_table(
    catalog: SqlCatalog, name: String, footers: ParquetFooters
) raises:
    """Refuse the catalog table `name` when the schema of any Parquet file it
    names is not the schema its source holds.

    Raises:
        Error when `name` is unknown, is not a Parquet table, or a file's
        footer does not read or disagrees; the error names the file.
    """
    var table = catalog.table_of(name)
    if table.source.tag != SOURCE_VARIANT_PARQUET:
        raise Error("parquet table '" + name + "': the table is not a Parquet table")
    ref ps = table.source._parquet.value()
    var expected = ps.schema()
    for i in range(len(ps.paths)):
        check_registered_schema(name, String(ps.paths[i]), expected, footers)


def add_catalog_table_scan(
    mut inputs: LoweringInputs,
    catalog: SqlCatalog,
    table: String,
    footers: ParquetFooters,
    source: ParquetSource,
) raises:
    """Append the facts of the next scan, a scan of the files of `source`,
    which are some of the files of the Parquet table `table` (the optimizer's
    partition pruning can leave a subset). Only those files are checked against
    the table's schema and folded, so a file the scan does not read cannot
    refuse it or widen its facts.

    Raises:
        Error naming the table and file when a schema disagrees, the table is
        not a Parquet table, or a footer does not read.
    """
    var t = catalog.table_of(table)
    if t.source.tag != SOURCE_VARIANT_PARQUET:
        raise Error("parquet table '" + table + "': the table is not a Parquet table")
    var expected = t.source._parquet.value().schema()
    for i in range(len(source.paths)):
        check_registered_schema(
            table, String(source.paths[i]), expected, footers
        )
    add_parquet_files_scan(inputs, footers, source)


def add_catalog_scan(
    mut inputs: LoweringInputs,
    catalog: SqlCatalog,
    table: String,
    footers: ParquetFooters,
) raises:
    """Append the facts of the next scan, a scan of the Parquet table `table`
    of `catalog`, folded over every file of the table. The files are checked
    against the table's schema first (`check_catalog_table`), so a scan is
    never lowered on facts of a file the plan was not bound to.

    Raises:
        Error naming the table and file when a schema disagrees, the table is
        not a Parquet table, or a footer does not read.
    """
    check_catalog_table(catalog, table, footers)
    var t = catalog.table_of(table)
    ref ps = t.source._parquet.value()
    add_parquet_files_scan(inputs, footers, ps)
