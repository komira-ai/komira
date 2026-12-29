"""The corpus keys and the keys of each query's top-level ORDER BY.

`KEYS` lists the corpus keys the lanes implement. `ORDER_KEYS` maps each
key to its ORDER BY as `(column, descending, nulls_first)` triples, `column`
the zero-based index of an output column, in the order the keys are written;
a query without an ORDER BY has none. The runner takes the same keys as
`--order-key <column>[:desc][:nulls_first]`.

`order_keys_of(sql, columns)` reads the keys out of a query's text and its
output column names, and the tiny reference (tiny_reference.py) holds
`ORDER_KEYS` to it for every query, so a key edited here without its query
(or a query edited without its key) fails there.

The TPC-H queries are derived from TPC-H; not comparable to published TPC-H
results.
"""

import re

KEYS = (
    [f"tpch/q{n}" for n in range(1, 23)]
    + [f"h2o/q{n}" for n in range(1, 11)]
    + [f"h2o/j{n}" for n in range(1, 6)]
)

ORDER_KEYS = {
    "tpch/q1": ((0, False, False), (1, False, False)),
    "tpch/q2": ((0, True, False), (2, False, False), (1, False, False), (3, False, False)),
    "tpch/q3": ((1, True, False), (2, False, False)),
    "tpch/q4": ((0, False, False),),
    "tpch/q5": ((1, True, False),),
    "tpch/q6": (),
    "tpch/q7": ((0, False, False), (1, False, False), (2, False, False)),
    "tpch/q8": ((0, False, False),),
    "tpch/q9": ((0, False, False), (1, True, False)),
    "tpch/q10": ((2, True, False),),
    "tpch/q11": ((1, True, False),),
    "tpch/q12": ((0, False, False),),
    "tpch/q13": ((1, True, False), (0, True, False)),
    "tpch/q14": (),
    "tpch/q15": ((0, False, False),),
    "tpch/q16": ((3, True, False), (0, False, False), (1, False, False), (2, False, False)),
    "tpch/q17": (),
    "tpch/q18": ((4, True, False), (3, False, False)),
    "tpch/q19": (),
    "tpch/q20": ((0, False, False),),
    "tpch/q21": ((1, True, False), (0, False, False)),
    "tpch/q22": ((0, False, False),),
    "h2o/q1": (),
    "h2o/q2": (),
    "h2o/q3": (),
    "h2o/q4": (),
    "h2o/q5": (),
    "h2o/q6": (),
    "h2o/q7": (),
    "h2o/q8": (),
    "h2o/q9": (),
    "h2o/q10": (),
    "h2o/j1": (),
    "h2o/j2": (),
    "h2o/j3": (),
    "h2o/j4": (),
    "h2o/j5": (),
}


def corpus_queries(tpch_text, h2o_text):
    """{corpus key: SQL text} from the text of src/bench_corpus/tpch.mojo and
    h2o.mojo, whose `comptime _Qn = \"\"\"...\"\"\"` strings (`_Jn` for the h2o
    joins) are the queries."""
    queries = {}
    for _kind, number, text in re.findall(r'comptime _([QJ])(\d+) = """(.*?)"""', tpch_text, re.DOTALL):
        queries["tpch/q" + number] = text
    for kind, number, text in re.findall(r'comptime _([QJ])(\d+) = """(.*?)"""', h2o_text, re.DOTALL):
        queries["h2o/{}{}".format(kind.lower(), number)] = text
    return queries


def _top_level(sql):
    """`sql` with every parenthesised part and quoted text blanked, so a
    keyword found in the result is at the top level."""
    out = []
    depth = 0
    quote = False
    for ch in sql:
        if quote:
            out.append(" ")
            quote = ch != "'"
        elif ch == "'":
            quote = True
            out.append(" ")
        elif ch == "(":
            depth += 1
            out.append(" ")
        elif ch == ")":
            depth -= 1
            out.append(" ")
        else:
            out.append(ch if depth == 0 else " ")
    return "".join(out)


def order_keys_of(sql, columns):
    """The top-level ORDER BY of `sql` as `(column, descending, nulls_first)`
    triples, `columns` being the query's output column names. An item must be
    an output column's name (or its one-based position); raises ValueError
    otherwise."""
    blanked = _top_level(sql)
    found = list(re.finditer(r"\border\s+by\b", blanked, re.IGNORECASE))
    if not found:
        return ()
    start = found[-1].end()
    tail = re.split(r"\blimit\b", blanked[start:], flags=re.IGNORECASE)[0]
    keys = []
    for item in tail.split(","):
        words = item.split()
        descending = False
        nulls_first = False
        while words and words[-1].lower() in ("asc", "desc", "first", "last", "nulls"):
            word = words.pop().lower()
            if word == "desc":
                descending = True
            elif word == "first":
                nulls_first = True
        name = " ".join(words)
        if name.isdigit():
            index = int(name) - 1
        elif name in columns:
            index = list(columns).index(name)
        else:
            raise ValueError("ORDER BY item {!r} is not an output column of {}".format(name, list(columns)))
        keys.append((index, descending, nulls_first))
    return tuple(keys)
