# =============================================================================
# postgres_split — the splits a Postgres scan is read in.
# =============================================================================
#
# docs/design/database_source.md, "Parallel reads". A read is one split, or
# several that each import the snapshot one coordinating transaction exported:
#
#   a table      page ranges of `ctid`, `PG_PAGES_PER_SPLIT` pages each, when
#                the relation is an ordinary table or a materialized view
#                (`relkind` 'r' or 'm') of more than that many pages
#                (`relpages`, an estimate). Split i reads pages
#                [i * 1000, (i + 1) * 1000); the first split has no lower
#                bound and the last no upper bound, so a page beyond the
#                estimate is read too. A view, a foreign table or a
#                partitioned parent has no ctid range to cut: one split.
#   a query      one split, or, with `partition_on`, the ranges of an integer
#                column of its result (`PgPartition`), cut as the SQLite query
#                kind cuts them (`src/db_sqlite/partition.mojo`):
#
#                  count  = min(num, hi - lo + 1)
#                  cut(i) = lo + floor(i * (hi - lo + 1) / count)  (1 <= i < count)
#
#                computed in 128 bits. The first range also reads NULLs and
#                the first and last are open-ended, so the ranges together are
#                exactly the query's rows; `lo` and `hi` only place the cuts.
#                One range is the query as written.
#
# Each split's text is in postgres_sql.mojo. `POSTGRES_SCAN_MAX_CONNECTIONS`
# bounds the connections that read the splits of one scan.
# =============================================================================


comptime PG_PAGES_PER_SPLIT = 1000
"""The pages of a table one ctid split reads."""

comptime POSTGRES_SCAN_MAX_CONNECTIONS = 8
"""The most connections that read the splits of one scan, besides the one that
exported the snapshot. A constant, not a setting."""

comptime _I128 = DType.int128


struct PgPartition(Copyable, Movable):
    """A query read split into `num` ranges of the integer column `column` of
    its result. `lo` and `hi`, both or neither, place the cut points; without
    them the column's MIN and MAX in the query's result, read inside the
    scan's snapshot, do. They are not bounds: a value outside them is read
    too."""

    var column: String
    var num: Int
    var lo: Optional[Int64]
    var hi: Optional[Int64]

    def __init__(
        out self,
        var column: String,
        num: Int,
        *,
        lo: Optional[Int64] = None,
        hi: Optional[Int64] = None,
    ):
        """The caller checks the values: `column` is not empty, `num` is at
        least 1, `lo` and `hi` come together and `lo` is not above `hi`
        (`postgres_binding_from_params` refuses each by name)."""
        self.column = column^
        self.num = num
        self.lo = lo
        self.hi = hi


def pg_table_split_count(relkind: String, relpages: Int64) -> Int:
    """The splits of a table whose `pg_class` row says `relkind` and
    `relpages`: one for a relation that is not an ordinary table or a
    materialized view, or of at most `PG_PAGES_PER_SPLIT` pages (a `relpages`
    of -1, never vacuumed, among them); otherwise one per 1000 pages, the
    last taking the rest."""
    if relkind != String("r") and relkind != String("m"):
        return 1
    if relpages <= Int64(PG_PAGES_PER_SPLIT):
        return 1
    var per = Int64(PG_PAGES_PER_SPLIT)
    return Int((relpages + per - 1) // per)


def _span(lo: Int64, hi: Int64) -> Scalar[_I128]:
    """The number of values from `lo` to `hi` (lo <= hi): up to 2**64."""
    return hi.cast[_I128]() - lo.cast[_I128]() + Scalar[_I128](1)


def pg_partition_count(lo: Int64, hi: Int64, num: Int) -> Int:
    """The ranges `num` asks for between `lo` and `hi` (lo <= hi): `num`, or
    the number of values from lo to hi when that is smaller."""
    var span = _span(lo, hi)
    if span < Int64(num).cast[_I128]():
        return Int(span.cast[DType.int64]())
    return num


def pg_partition_cut(lo: Int64, hi: Int64, count: Int, i: Int) -> Int64:
    """Where range `i` of `count` starts (1 <= i < count)."""
    var offset = (Int64(i).cast[_I128]() * _span(lo, hi)) // Int64(
        count
    ).cast[_I128]()
    return (lo.cast[_I128]() + offset).cast[DType.int64]()


def pg_split_worker_count(splits: Int, connections: Int) -> Int:
    """How many connections read `splits` splits when a scan may open
    `connections` of them: at most one per split, at least one, and never
    more than `POSTGRES_SCAN_MAX_CONNECTIONS`."""
    var n = min(splits, connections)
    n = min(n, POSTGRES_SCAN_MAX_CONNECTIONS)
    return max(n, 1)
