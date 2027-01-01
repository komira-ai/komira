"""komira's joins and concat against libkomira itself: `LazyFrame.join`,
`LazyFrame.join_where` and `concat` over CSV files the test writes, each
answer the exact table, its rows sorted where a join or a concat gives no
order.

The left frame `l` has the keys 1, 2, 3 and a NULL; the right frame `r` has
2, 3 twice, 5 and a NULL, and a column `v` the left has too.

What it holds:
- each `how` komira's Python frames take, on `on="id"`, with polars' output
  columns: inner and left keep one key and name the right `v` `v_right`;
  full keeps both keys (`id_right`) and, with `coalesce=True`, one merged
  key; right gives the left columns but the key, then the right ones; semi
  and anti the left rows that have a match and those that have none; cross
  every pair, the right `id` named `id_right`; a NULL key matches nothing;
- `left_on` and `right_on` of two names, `on` of a list of two names,
  `suffix`, and `coalesce=False` on an inner join, which keeps the right key;
- `join_where` of rank 75's two shapes, a reading between a band's bounds
  (`is_between`) and between two predicates (`>=` and `<`), equal to the
  task page's expected_output.txt; and `join_where` naming a right column
  with `suffix` in its predicate;
- `concat` of two frames, of a frame with itself, and of one frame, with
  verbs after it;
- a join of two `files` sources, each bound under a name of its own; a join
  written by a sink and read back; a join collected with a `Progress`, which
  reads its last segment;
- what `collect` refuses, with its code, stage and words: a `how` of the
  join and of the concat before any file is read (the files are not
  there), a key that is not a column (COLUMN_NOT_FOUND, naming the columns),
  a key of another type on each side, and concat's frames of other columns.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from komira import LazyFrame, Progress, col, concat, files, scan_csv, scan_parquet
from komira_error import KomiraError, Stage


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _write(path: String, text: String) raises -> String:
    with open(path, "w") as f:
        f.write(text)
    return path


comptime _L = "id,name,v\n1,a,10\n2,b,20\n3,c,30\n,d,40\n"
comptime _R = "id,v,w\n2,200,x\n3,300,y\n3,301,z\n5,500,q\n,600,n\n"


def _l(name: String) raises -> LazyFrame:
    return scan_csv(_write(_scratch(name) + "/l.csv", _L))


def _r(name: String) raises -> LazyFrame:
    return scan_csv(_write(_scratch(name) + "/r.csv", _R))


def _refusal(frame: LazyFrame) -> KomiraError:
    try:
        _ = frame.collect()
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "collected")


def _check(e: KomiraError, code: String, stage: Stage, message: String) raises:
    assert_equal(e.code.value(), code)
    assert_true(e.stage == stage)
    assert_equal(String(e), message)


comptime _INNER = (
    "+-----+------+-----+---------+-----+\n"
    + "| id  | name | v   | v_right | w   |\n"
    + "| i64 | str  | i64 | i64     | str |\n"
    + "+-----+------+-----+---------+-----+\n"
    + "|   2 | b    |  20 |     200 | x   |\n"
    + "|   3 | c    |  30 |     300 | y   |\n"
    + "|   3 | c    |  30 |     301 | z   |\n"
    + "+-----+------+-----+---------+-----+\n"
    + "3 rows"
)

comptime _INNER_SUFFIX = (
    "+-----+------+-----+-----+-----+\n"
    + "| id  | name | v   | v_r | w   |\n"
    + "| i64 | str  | i64 | i64 | str |\n"
    + "+-----+------+-----+-----+-----+\n"
    + "|   2 | b    |  20 | 200 | x   |\n"
    + "|   3 | c    |  30 | 300 | y   |\n"
    + "|   3 | c    |  30 | 301 | z   |\n"
    + "+-----+------+-----+-----+-----+\n"
    + "3 rows"
)

comptime _INNER_KEPT = (
    "+-----+------+-----+----------+---------+-----+\n"
    + "| id  | name | v   | id_right | v_right | w   |\n"
    + "| i64 | str  | i64 | i64      | i64     | str |\n"
    + "+-----+------+-----+----------+---------+-----+\n"
    + "|   2 | b    |  20 |        2 |     200 | x   |\n"
    + "|   3 | c    |  30 |        3 |     300 | y   |\n"
    + "|   3 | c    |  30 |        3 |     301 | z   |\n"
    + "+-----+------+-----+----------+---------+-----+\n"
    + "3 rows"
)

comptime _LEFT = (
    "+------+------+-----+---------+------+\n"
    + "| id   | name | v   | v_right | w    |\n"
    + "| i64  | str  | i64 | i64     | str  |\n"
    + "+------+------+-----+---------+------+\n"
    + "| NULL | d    |  40 |    NULL | NULL |\n"
    + "|    1 | a    |  10 |    NULL | NULL |\n"
    + "|    2 | b    |  20 |     200 | x    |\n"
    + "|    3 | c    |  30 |     300 | y    |\n"
    + "|    3 | c    |  30 |     301 | z    |\n"
    + "+------+------+-----+---------+------+\n"
    + "5 rows"
)

comptime _FULL = (
    "+------+------+------+----------+---------+------+\n"
    + "| id   | name | v    | id_right | v_right | w    |\n"
    + "| i64  | str  | i64  | i64      | i64     | str  |\n"
    + "+------+------+------+----------+---------+------+\n"
    + "| NULL | d    |   40 |     NULL |    NULL | NULL |\n"
    + "| NULL | NULL | NULL |     NULL |     600 | n    |\n"
    + "| NULL | NULL | NULL |        5 |     500 | q    |\n"
    + "|    1 | a    |   10 |     NULL |    NULL | NULL |\n"
    + "|    2 | b    |   20 |        2 |     200 | x    |\n"
    + "|    3 | c    |   30 |        3 |     300 | y    |\n"
    + "|    3 | c    |   30 |        3 |     301 | z    |\n"
    + "+------+------+------+----------+---------+------+\n"
    + "7 rows"
)

comptime _FULL_MERGED = (
    "+------+------+------+---------+------+\n"
    + "| id   | name | v    | v_right | w    |\n"
    + "| i64  | str  | i64  | i64     | str  |\n"
    + "+------+------+------+---------+------+\n"
    + "| NULL | d    |   40 |    NULL | NULL |\n"
    + "| NULL | NULL | NULL |     600 | n    |\n"
    + "|    1 | a    |   10 |    NULL | NULL |\n"
    + "|    2 | b    |   20 |     200 | x    |\n"
    + "|    3 | c    |   30 |     300 | y    |\n"
    + "|    3 | c    |   30 |     301 | z    |\n"
    + "|    5 | NULL | NULL |     500 | q    |\n"
    + "+------+------+------+---------+------+\n"
    + "7 rows"
)

comptime _RIGHT = (
    "+------+------+------+-----+\n"
    + "| name | v    | id   | w   |\n"
    + "| str  | i64  | i64  | str |\n"
    + "+------+------+------+-----+\n"
    + "| NULL | NULL | NULL | n   |\n"
    + "| b    |   20 |    2 | x   |\n"
    + "| c    |   30 |    3 | y   |\n"
    + "| c    |   30 |    3 | z   |\n"
    + "| NULL | NULL |    5 | q   |\n"
    + "+------+------+------+-----+\n"
    + "5 rows"
)

comptime _SEMI = (
    "+-----+------+-----+\n"
    + "| id  | name | v   |\n"
    + "| i64 | str  | i64 |\n"
    + "+-----+------+-----+\n"
    + "|   2 | b    |  20 |\n"
    + "|   3 | c    |  30 |\n"
    + "+-----+------+-----+\n"
    + "2 rows"
)

comptime _ANTI = (
    "+------+------+-----+\n"
    + "| id   | name | v   |\n"
    + "| i64  | str  | i64 |\n"
    + "+------+------+-----+\n"
    + "| NULL | d    |  40 |\n"
    + "|    1 | a    |  10 |\n"
    + "+------+------+-----+\n"
    + "2 rows"
)

comptime _CROSS = (
    "+-----+------+----------+-----+\n"
    + "| id  | name | id_right | w   |\n"
    + "| i64 | str  | i64      | str |\n"
    + "+-----+------+----------+-----+\n"
    + "|   1 | a    |        2 | x   |\n"
    + "|   1 | a    |        3 | y   |\n"
    + "|   2 | b    |        2 | x   |\n"
    + "|   2 | b    |        3 | y   |\n"
    + "+-----+------+----------+-----+\n"
    + "4 rows"
)

comptime _LEFT_ON = (
    "+-----+------+-----+-----+\n"
    + "| id  | name | v   | w   |\n"
    + "| i64 | str  | i64 | str |\n"
    + "+-----+------+-----+-----+\n"
    + "|   2 | b    |  20 | x   |\n"
    + "|   3 | c    |  30 | y   |\n"
    + "|   3 | c    |  30 | z   |\n"
    + "+-----+------+-----+-----+\n"
    + "3 rows"
)

comptime _TWO_KEYS = (
    "+-----+------+-----+-------+\n"
    + "| id  | name | v   | score |\n"
    + "| i64 | str  | i64 | i64   |\n"
    + "+-----+------+-----+-------+\n"
    + "|   2 | b    |  20 |     1 |\n"
    + "|   3 | c    |  30 |     3 |\n"
    + "+-----+------+-----+-------+\n"
    + "2 rows"
)

comptime _WHERE_SUFFIX = (
    "+-----+------+----------+-----+\n"
    + "| id  | name | id_other | w   |\n"
    + "| i64 | str  | i64      | str |\n"
    + "+-----+------+----------+-----+\n"
    + "|   2 | b    |        2 | x   |\n"
    + "|   3 | c    |        3 | y   |\n"
    + "|   3 | c    |        3 | z   |\n"
    + "+-----+------+----------+-----+\n"
    + "3 rows"
)

comptime _CONCAT = (
    "+-----+------+-----+\n"
    + "| id  | name | v   |\n"
    + "| i64 | str  | i64 |\n"
    + "+-----+------+-----+\n"
    + "|   1 | a    |  10 |\n"
    + "|   2 | b    |  20 |\n"
    + "|   3 | c    |  30 |\n"
    + "+-----+------+-----+\n"
    + "3 rows"
)

comptime _CONCAT_SELF = (
    "+------+-----+\n"
    + "| id   | n   |\n"
    + "| i64  | i64 |\n"
    + "+------+-----+\n"
    + "| NULL |   2 |\n"
    + "|    1 |   2 |\n"
    + "|    2 |   2 |\n"
    + "|    3 |   2 |\n"
    + "+------+-----+\n"
    + "4 rows"
)

comptime _BANDED = (
    "+-----+---------+------+\n"
    + "| id  | reading | band |\n"
    + "| i64 | i64     | str  |\n"
    + "+-----+---------+------+\n"
    + "|   1 |       5 | low  |\n"
    + "|   2 |      10 | mid  |\n"
    + "|   3 |      19 | mid  |\n"
    + "|   4 |      25 | high |\n"
    + "+-----+---------+------+\n"
    + "4 rows"
)

comptime _HALF_OPEN = (
    "+-----+------+\n"
    + "| id  | band |\n"
    + "| i64 | str  |\n"
    + "+-----+------+\n"
    + "|   1 | low  |\n"
    + "|   2 | mid  |\n"
    + "|   4 | high |\n"
    + "+-----+------+\n"
    + "3 rows"
)


def test_inner_join_keeps_one_key_and_suffixes_the_right_name() raises:
    var got = _l("inner").join(_r("inner"), on="id").sort("id", "v_right").collect()
    assert_equal(String(got), _INNER)


def test_left_join_keeps_every_left_row() raises:
    var got = _l("left").join(_r("left"), on="id", how="left").sort("id", "v_right").collect()
    assert_equal(String(got), _LEFT)


def test_full_join_keeps_both_keys() raises:
    var got = _l("full").join(_r("full"), on="id", how="full").sort("id", "id_right", "v_right").collect()
    assert_equal(String(got), _FULL)


def test_full_join_with_coalesce_merges_the_keys() raises:
    var got = _l("full_merged").join(_r("full_merged"), on="id", how="full", coalesce=True).sort("id", "v_right")
    assert_equal(String(got.collect()), _FULL_MERGED)


def test_right_join_gives_the_right_rows() raises:
    var right = _r("right").select("id", "w")
    var got = _l("right").join(right, on="id", how="right").sort("id", "w").collect()
    assert_equal(String(got), _RIGHT)


def test_semi_and_anti_joins_give_left_rows() raises:
    assert_equal(String(_l("semi").join(_r("semi"), on="id", how="semi").sort("id").collect()), _SEMI)
    assert_equal(String(_l("anti").join(_r("anti"), on="id", how="anti").sort("id").collect()), _ANTI)


def test_cross_join_gives_every_pair() raises:
    var left = _l("cross").filter(col("id") <= 2).select("id", "name")
    var right = _r("cross").filter(col("v") <= 300).select("id", "w")
    var got = left.join(right, how="cross").sort("id", "id_right").collect()
    assert_equal(String(got), _CROSS)


def test_left_on_and_right_on_name_two_columns() raises:
    var right = _r("left_on").select(col("id").alias("rid"), col("w"))
    var got = _l("left_on").join(right, left_on="id", right_on="rid").sort("id", "w").collect()
    assert_equal(String(got), _LEFT_ON)


def test_on_a_list_of_two_columns() raises:
    var right = scan_csv(_write(_scratch("two_keys") + "/s.csv", "id,name,score\n2,b,1\n3,x,2\n3,c,3\n"))
    var got = _l("two_keys").join(right, on=["id", "name"]).sort("id").collect()
    assert_equal(String(got), _TWO_KEYS)


def test_suffix_and_coalesce_false() raises:
    var suffixed = _l("suffix").join(_r("suffix"), on="id", suffix="_r").sort("id", "v_r").collect()
    assert_equal(String(suffixed), _INNER_SUFFIX)
    var kept = _l("kept").join(_r("kept"), on="id", coalesce=False).sort("id", "v_right").collect()
    assert_equal(String(kept), _INNER_KEPT)


def _rank_75() raises -> String:
    """Rank 75's two joins, as its Mojo example runs them, and what the
    example prints."""
    var dir = _scratch("rank_75")
    var readings = scan_csv(_write(dir + "/readings.csv", "id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n"))
    var bands = scan_csv(_write(dir + "/bands.csv", "band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n"))
    var inside = readings.join_where(bands, col("reading").is_between(col("lo"), col("hi")))
    var banded = inside.select("id", "reading", "band").sort("id").collect()
    assert_equal(String(banded), _BANDED)
    var half_open = readings.join_where(bands, col("reading") >= col("lo"), col("reading") < col("hi"))
    var half = half_open.select("id", "band").sort("id").collect()
    assert_equal(String(half), _HALF_OPEN)
    return String(banded) + "\n" + String(half) + "\n"


def test_join_where_is_rank_75s_expected_output() raises:
    with open("task75/expected_output.txt", "r") as f:
        assert_equal(_rank_75(), f.read())


def test_join_where_names_the_right_columns_with_suffix() raises:
    var left = _l("where_suffix").select("id", "name")
    var right = _r("where_suffix").select("id", "w")
    var got = left.join_where(right, col("id") == col("id_other"), suffix="_other").sort("id", "w").collect()
    assert_equal(String(got), _WHERE_SUFFIX)


def test_concat_puts_the_rows_one_after_another() raises:
    var l = _l("concat")
    var two = concat([l.filter(col("id") <= 2), l.filter(col("id") >= 3)]).sort("id").collect()
    assert_equal(String(two), _CONCAT)
    var self_twice = concat([l.copy(), l.copy()]).group_by("id").agg(col("name").count().alias("n")).sort("id").collect()
    assert_equal(String(self_twice), _CONCAT_SELF)
    var one = concat([l.filter(col("id") >= 1)]).sort("id").collect()
    assert_equal(String(one), _CONCAT)


def test_a_join_of_two_files_sources() raises:
    var dir = _scratch("files")
    _l("files_l").sink_parquet(dir + "/l.parquet")
    _r("files_r").sink_parquet(dir + "/r.parquet")
    var got = scan_parquet(files(dir + "/l.parquet")).join(scan_parquet(files(dir + "/r.parquet")), on="id")
    assert_equal(String(got.sort("id", "v_right").collect()), _INNER)


def test_a_join_is_written_by_a_sink() raises:
    var out = _scratch("sink") + "/joined.csv"
    _l("sink_l").join(_r("sink_r"), on="id").sink_csv(out)
    assert_equal(String(scan_csv(out).sort("id", "v_right").collect()), _INNER)


struct _Last(Movable, Progress):
    var done: Int
    var total: Int

    def __init__(out self):
        self.done = -1
        self.total = -1

    def __call__(mut self, done: Int, total: Int) raises KomiraError:
        self.done = done
        self.total = total


def test_a_join_collected_with_progress() raises:
    var p = _Last()
    var got = _l("progress").join(_r("progress"), on="id").sort("id", "v_right").collect(progress=p)
    assert_equal(String(got), _INNER)
    assert_true(p.total > 0)
    assert_equal(p.done, p.total)


def test_collect_refuses_a_how_before_reading_a_file() raises:
    var missing = scan_csv(_scratch("missing") + "/none.csv")
    _check(
        _refusal(missing.join(missing, on="id", how="outer")),
        "ARGUMENT_INVALID",
        Stage.SETUP,
        "join: how must be one of 'inner', 'left', 'right', 'full', 'semi', 'anti', 'cross', not 'outer'",
    )
    _check(
        _refusal(concat([missing.copy(), missing.copy()], how="diagonal")),
        "EXPRESSION_UNSUPPORTED",
        Stage.BIND,
        "concat: how='diagonal' is not supported; only how='vertical' is",
    )


def test_collect_refuses_keys_and_columns_by_name() raises:
    var l = _l("refusals")
    var r = _r("refusals")
    _check(
        _refusal(l.join(r, on="name")),
        "COLUMN_NOT_FOUND",
        Stage.BIND,
        'column "name" not found; the columns are: id, v, w',
    )
    _check(
        _refusal(l.join(r, left_on="id", right_on="w")),
        "EXPRESSION_UNSUPPORTED",
        Stage.BIND,
        "join: the key 'id' is of type Int64 on the left and 'w' of type String on the right; cast one side to"
        " the other's type first",
    )
    _check(
        _refusal(concat([l.copy(), r.copy()])),
        "EXPRESSION_UNSUPPORTED",
        Stage.BIND,
        "concat: frame 1 has the columns (id, v, w) and frame 0 has (id, name, v); how='vertical' needs the same"
        " names in the same order",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
