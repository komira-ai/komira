# =============================================================================
# sql_parquet_catalog: Parquet tables of a SQL catalog, over the footer cache.
# =============================================================================
#
# `catalog_tables` registers a file, a glob or a directory as a table of a
# `sql.SqlCatalog` (`register_parquet_table`), refuses a registered schema that
# disagrees with a file of the table (`check_registered_schema`,
# `check_catalog_table`), and appends the lowering facts of a scan of a
# catalog table (`add_catalog_scan`, `add_catalog_table_scan`), all through
# `parquet_footers.ParquetFooters`.
#
# Import the module by name (`from sql_parquet_catalog.catalog_tables import
# register_parquet_table`). This file exports nothing.
# =============================================================================
