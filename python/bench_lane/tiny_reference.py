"""Writes the tiny reference of the lanes: tiny datasets and DuckDB's answers
to every corpus query over them (the `tiny_reference` target of
python/bench_lane/BUCK, a `python_oracle`).

    tiny_reference.py <output directory> <data directory>

The data directory holds `tpch.mojo` and `h2o.mojo`, the corpus files
(src/bench_corpus), whose `comptime _Qn = \"\"\"...\"\"\"` and `_Jn` strings are the
queries. The output directory gets

    tpch/<table>.parquet               region nation part supplier partsupp
                                       customer orders lineitem
    h2o_groupby/x.parquet
    h2o_join/{x,small,medium,big}.parquet
    answers.json                       {"<key>": {"columns", "types", "rows",
                                       "order_keys", "sql"}} for every corpus
                                       key; `sql` is the query text as DuckDB
                                       ran it

`types` are DuckDB's declared types (DESCRIBE); `rows` are arrays in the JSON
forms of the lane contract (lane_arrow.py); `order_keys` are the keys of the
query's top-level ORDER BY. A query without one has its rows written in the
order of their text, so the file does not depend on DuckDB's row order.

The script fails, naming the key, when a query answers no row, when
`corpus_keys.ORDER_KEYS` is not the ORDER BY of the query's text, or when a
query with ORDER BY and LIMIT has rows at its limit that its ORDER BY cannot
tell apart (a different answer would then be as correct as DuckDB's).

Derived from TPC-H; not comparable to published TPC-H results.
"""

import json
import os
import re
import sys

import duckdb

import corpus_keys
import lane_arrow
import tiny_data

_TPCH_TABLES = ("region", "nation", "part", "supplier", "partsupp", "customer", "orders", "lineitem")


def _quoted(path):
    return "'" + path.replace("'", "''") + "'"


def write_dataset(directory, tables):
    """Writes each of `tables` ({name: pyarrow.Table}) as Parquet with DuckDB,
    the writer of the staged corpus data, on one thread."""
    os.makedirs(directory, exist_ok=True)
    con = duckdb.connect()
    con.execute("SET threads = 1")
    for name in sorted(tables):
        con.register("source_" + name, tables[name])
        con.execute(
            "COPY (SELECT * FROM source_{}) TO {} (FORMAT PARQUET)".format(
                name, _quoted(os.path.join(directory, name + ".parquet"))
            )
        )
    con.close()


def _connect(directory, names):
    con = duckdb.connect()
    con.execute("SET threads = 1")
    for name in names:
        con.execute(
            "CREATE VIEW {} AS SELECT * FROM read_parquet({})".format(
                name, _quoted(os.path.join(directory, name + ".parquet"))
            )
        )
    return con


def _arrow(con, sql):
    cursor = con.execute(sql)
    fetch = getattr(cursor, "to_arrow_table", None) or cursor.fetch_arrow_table
    return fetch()


_LIMIT = re.compile(r"\blimit\s+(\d+)\s*$", re.IGNORECASE)


def _held_at_limit(con, key, sql, keys):
    """Raises when the rows at the limit of `sql` are tied on `keys`."""
    match = _LIMIT.search(sql)
    if not match or not keys:
        return
    limit = int(match.group(1))
    unlimited = lane_arrow.cell_texts(_arrow(con, sql[: match.start()]))
    count = len(unlimited[0]) if unlimited else 0
    if count <= limit:
        return
    at = tuple(unlimited[k[0]][limit - 1] for k in keys)
    after = tuple(unlimited[k[0]][limit] for k in keys)
    assert at != after, "{}: rows {} and {} are tied on the ORDER BY at the LIMIT".format(key, limit, limit + 1)


def answer_of(con, key, sql):
    """The answers.json entry of one query as text."""
    table = _arrow(con, sql)
    assert table.num_rows > 0, "{}: DuckDB answers no row over the tiny data".format(key)
    columns = table.column_names
    keys = corpus_keys.order_keys_of(sql, columns)
    assert keys == corpus_keys.ORDER_KEYS[key], "{}: ORDER BY keys are {}, corpus_keys.ORDER_KEYS has {}".format(
        key, keys, corpus_keys.ORDER_KEYS[key]
    )
    _held_at_limit(con, key, sql, keys)
    con.execute("CREATE OR REPLACE TEMP VIEW answer AS " + sql)
    described = con.execute("DESCRIBE answer").fetchall()
    assert [d[0] for d in described] == columns, "{}: DESCRIBE names {} not {}".format(
        key, [d[0] for d in described], columns
    )
    types = [d[1] for d in described]
    cells = lane_arrow.cell_texts(table)
    rows = ["[" + ",".join(c[i] for c in cells) + "]" for i in range(table.num_rows)]
    if not keys:
        rows.sort()
    return '{{"columns":{},"types":{},"rows":[{}],"order_keys":{},"sql":{}}}'.format(
        json.dumps(columns),
        json.dumps(types),
        ",\n".join(rows),
        json.dumps([list(k) for k in keys]),
        json.dumps(sql),
    )


def main(argv):
    out_dir, data_dir = argv[1], argv[2]
    with open(os.path.join(data_dir, "tpch.mojo"), encoding="utf-8") as f:
        tpch_text = f.read()
    with open(os.path.join(data_dir, "h2o.mojo"), encoding="utf-8") as f:
        h2o_text = f.read()
    queries = corpus_keys.corpus_queries(tpch_text, h2o_text)
    missing = [k for k in corpus_keys.KEYS if k not in queries]
    extra = [k for k in queries if k not in corpus_keys.KEYS]
    assert not missing and not extra, "corpus files lack {} and have {} beyond corpus_keys.KEYS".format(missing, extra)

    datasets = {
        "tpch": tiny_data.tpch_tables(),
        "h2o_groupby": tiny_data.h2o_groupby_tables(),
        "h2o_join": tiny_data.h2o_join_tables(),
    }
    for name, tables in datasets.items():
        write_dataset(os.path.join(out_dir, name), tables)

    def dataset_of(key):
        if key.startswith("tpch/"):
            return "tpch"
        return "h2o_join" if key.startswith("h2o/j") else "h2o_groupby"

    connections = {name: _connect(os.path.join(out_dir, name), sorted(tables)) for name, tables in datasets.items()}
    entries = []
    for key in corpus_keys.KEYS:
        entries.append("{}:{}".format(json.dumps(key), answer_of(connections[dataset_of(key)], key, queries[key])))
    with open(os.path.join(out_dir, "answers.json"), "w", encoding="utf-8") as f:
        f.write("{" + ",\n".join(entries) + "}\n")


if __name__ == "__main__":
    main(sys.argv)
