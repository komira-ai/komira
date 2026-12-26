# =============================================================================
# db_sqlite/partition.mojo — SqlitePartition: a query read split into ranges of
# an integer column, and the statements of those ranges.
# =============================================================================
#
# docs/design/database_source.md, "A query in the database's own SQL" and
# "Parallel reads". The ranges are cut between `lo` and `hi` (the values
# polars' `partition_range` gives, or the column's MIN and MAX, read first in
# the same read transaction): `count` ranges, where count is `num` or the
# number of values from lo to hi when that is smaller, and range i starts at
#
#   cut(i) = lo + floor(i * (hi - lo + 1) / count)       (1 <= i < count)
#
# computed in 128 bits, so the whole int64 range is cut without overflow.
# Distinct cuts, strictly increasing, since count is at most hi - lo + 1.
#
# Each range reads `SELECT * FROM (<query>\n) AS p WHERE <condition>`: the
# query's text unchanged, followed by a newline so that a trailing line comment
# in it cannot swallow the parenthesis. The first range's condition is
# `c < cut(1) OR c IS NULL`, a middle one's `c >= cut(i) AND c < cut(i+1)`, the
# last one's `c >= cut(count-1)`. The first and last ranges are open-ended, so
# a row below lo or above hi is read once, and a NULL is read once, with the
# first range: the ranges together are exactly the query's rows. One range is
# the query as written. The cuts are written as decimal literals; no cut is
# ever INT64_MIN, whose literal SQLite would not read as an integer.
# =============================================================================

from db_sqlite.reader_support import _quote_identifier


struct SqlitePartition(Copyable, Movable):
    """How a query read is split: into `num` ranges of the integer column
    `column`, read one after another on the read's one connection, inside one
    read transaction. `lo` and `hi`, both or neither, place the cut points;
    without them the column's MIN and MAX in the query's result do. They are
    not bounds: a value outside them is read too.

    `SqlitePartition("id", 4)`,
    `SqlitePartition("id", 4, lo=Int64(0), hi=Int64(999))`.
    """

    var column: String
    var num: Int
    var lo: Optional[Int64]
    var hi: Optional[Int64]

    def __init__(
        out self,
        column: String,
        num: Int,
        *,
        lo: Optional[Int64] = None,
        hi: Optional[Int64] = None,
    ) raises:
        """Raises: `column` is empty, `num` is below 1, one of `lo` and `hi`
        is given without the other, or `lo` is above `hi`."""
        if column == String(""):
            raise Error("SqlitePartition: column must name a column")
        if num < 1:
            raise Error(
                String("SqlitePartition: num must be at least 1, got ")
                + String(num)
            )
        if Bool(lo) != Bool(hi):
            raise Error("SqlitePartition: give both lo and hi, or neither")
        if lo and lo.value() > hi.value():
            raise Error(
                String("SqlitePartition: lo ")
                + String(lo.value())
                + " is above hi "
                + String(hi.value())
            )
        self.column = column
        self.num = num
        self.lo = lo
        self.hi = hi


comptime _I128 = DType.int128


def _span(lo: Int64, hi: Int64) -> Scalar[_I128]:
    """The number of values from `lo` to `hi` (lo <= hi): up to 2**64."""
    return hi.cast[_I128]() - lo.cast[_I128]() + Scalar[_I128](1)


def _partition_count(lo: Int64, hi: Int64, num: Int) -> Int:
    """The number of ranges `num` asks for between `lo` and `hi`: `num`, or
    the number of values from lo to hi when that is smaller."""
    var span = _span(lo, hi)
    if span < Int64(num).cast[_I128]():
        return Int(span.cast[DType.int64]())
    return num


def _partition_cut(lo: Int64, hi: Int64, count: Int, i: Int) -> Int64:
    """Where range `i` of `count` starts (1 <= i < count)."""
    var offset = (Int64(i).cast[_I128]() * _span(lo, hi)) // Int64(
        count
    ).cast[_I128]()
    return (lo.cast[_I128]() + offset).cast[DType.int64]()


def _subquery(query: String) -> String:
    return String("SELECT * FROM (") + query + "\n) AS p WHERE "


def _partition_sql(
    query: String, column: String, lo: Int64, hi: Int64, count: Int, i: Int
) -> String:
    """The statement of range `i` of `count` of `query` on `column`."""
    if count == 1:
        return query
    var c = _quote_identifier(column)
    if i == 0:
        return (
            _subquery(query)
            + c
            + " < "
            + String(_partition_cut(lo, hi, count, 1))
            + " OR "
            + c
            + " IS NULL"
        )
    var start = c + " >= " + String(_partition_cut(lo, hi, count, i))
    if i == count - 1:
        return _subquery(query) + start
    return (
        _subquery(query)
        + start
        + " AND "
        + c
        + " < "
        + String(_partition_cut(lo, hi, count, i + 1))
    )


def _bounds_sql(query: String, column: String) -> String:
    """The statement that reads the MIN and MAX of `column` in `query`'s
    result. Prepared for every partitioned read, so a query that cannot be a
    subquery is refused when the reader is made."""
    var c = _quote_identifier(column)
    return (
        String("SELECT MIN(")
        + c
        + "), MAX("
        + c
        + ") FROM ("
        + query
        + "\n) AS p"
    )
