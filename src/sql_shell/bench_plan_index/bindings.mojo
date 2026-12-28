# The tables of the benchmark datasets the stored plans are made over: the
# tiny h2o data the plan writer generates and the TPC-H scale factor 1 files,
# as `TableBinding`s over a directory.

from bench_data import h2o_groupby_manifest, h2o_join_manifest, tpch_manifest

from .tables import TableBinding, tables_of

comptime H2O_ROWS: Int = 20_000
"""The rows of the h2o group-by table and of the join's x and big tables."""
comptime H2O_GROUPS: Int = 100
"""The group count of the h2o group-by table."""
comptime H2O_SEED: UInt64 = 1
"""The seed of the h2o generators."""


def tpch_bindings(data_dir: String) raises -> List[TableBinding]:
    """The eight TPC-H tables of scale factor 1 under `data_dir`
    (`data_dir/tpch/sf1/<table>.parquet`)."""
    return tables_of(tpch_manifest(1), data_dir)


def h2o_bindings(data_dir: String, dataset: String) raises -> List[TableBinding]:
    """The tables of the h2o dataset `dataset` (`h2o_groupby` or `h2o_join`)
    the writer generates under `data_dir`."""
    if dataset == String("h2o_groupby"):
        return tables_of(h2o_groupby_manifest(H2O_ROWS, H2O_GROUPS, H2O_SEED), data_dir)
    if dataset == String("h2o_join"):
        return tables_of(h2o_join_manifest(H2O_ROWS, H2O_SEED), data_dir)
    raise Error("no h2o dataset " + dataset)
