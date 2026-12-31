# =============================================================================
# sdk_exec_iceberg: an Iceberg table a catalog resolves, registered on an
# sdk_exec engine context.
# =============================================================================
#
# - `engine_iceberg`: `register_iceberg_table`, which asks an
#   `iceberg_catalog.IcebergCatalog` where a table's current metadata is and
#   registers the table on the context's catalog under a name SQL reads.
#
# A library of its own so that sdk_exec's closure holds no catalog client and
# no HTTP stack. Import the module by name (`from
# sdk_exec_iceberg.engine_iceberg import register_iceberg_table`). This file
# exports nothing.
# =============================================================================
