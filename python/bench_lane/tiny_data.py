"""Tiny datasets of the corpus' shapes (src/bench_corpus/datasets.mojo), from a
fixed seed.

`tpch_tables()` returns the eight tables of the TPC-H schema, and
`h2o_groupby_tables()` and `h2o_join_tables()` the h2o tables, each as
{name: pyarrow.Table} with the declared types (INTEGER int32, BIGINT int64,
DECIMAL(15,2) decimal128(15,2), DATE date32, text string).

The data is built so that each of the 22 TPC-H queries and the 15 h2o queries
answers at least one row, and so that no query with ORDER BY and LIMIT has two
rows at its limit that its ORDER BY cannot tell apart: the string domains the
queries filter on are small (nations and regions are the standard ones, the
nations the queries name are well represented among suppliers and customers,
the part names, types, brands and containers include the values the queries
look for), and a few orders are written for the queries that need a rare shape
(an order of more than 300 items, a supplier whose line is the only late one
of its order, a forest part a Canadian supplier shipped in 1994, and so on).

The TPC-H tables are derived from TPC-H; not comparable to published TPC-H
results. Nothing here is the TPC-H generator, and no value is meant to look
like its output beyond the shapes the queries read.
"""

import datetime
import random
from decimal import Decimal

import pyarrow as pa

SEED = 7

REGIONS = ["AFRICA", "AMERICA", "ASIA", "EUROPE", "MIDDLE EAST"]

NATIONS = [
    ("ALGERIA", 0),
    ("ARGENTINA", 1),
    ("BRAZIL", 1),
    ("CANADA", 1),
    ("EGYPT", 4),
    ("ETHIOPIA", 0),
    ("FRANCE", 3),
    ("GERMANY", 3),
    ("INDIA", 2),
    ("INDONESIA", 2),
    ("IRAN", 4),
    ("IRAQ", 4),
    ("JAPAN", 2),
    ("JORDAN", 4),
    ("KENYA", 0),
    ("MOROCCO", 0),
    ("MOZAMBIQUE", 0),
    ("PERU", 1),
    ("CHINA", 2),
    ("ROMANIA", 3),
    ("SAUDI ARABIA", 4),
    ("VIETNAM", 2),
    ("RUSSIA", 3),
    ("UNITED KINGDOM", 3),
    ("UNITED STATES", 1),
]

_NATION_KEY = {name: key for key, (name, _) in enumerate(NATIONS)}

# The nations the queries name (and the Asian ones of query 5), most of the
# suppliers and customers sit in.
_HOT = [
    _NATION_KEY[n]
    for n in ("FRANCE", "GERMANY", "BRAZIL", "CANADA", "SAUDI ARABIA", "INDIA", "JAPAN", "UNITED KINGDOM")
]

_WORDS = [
    "accounts", "asymptotes", "blithely", "bold", "carefully", "courts", "deposits", "dolphins", "dependencies",
    "foxes", "furiously", "ideas", "instructions", "packages", "pinto", "platelets", "quickly", "regular",
    "slyly", "theodolites",
]

_COLORS = [
    "almond", "antique", "aquamarine", "azure", "beige", "bisque", "black", "blue", "brown", "burlywood",
    "chartreuse", "coral", "cornflower", "forest", "green", "khaki", "lace", "lavender", "lime", "olive",
]

_TYPE_1 = ["STANDARD", "SMALL", "MEDIUM", "LARGE", "ECONOMY", "PROMO"]
_TYPE_2 = ["ANODIZED", "BURNISHED", "PLATED", "POLISHED", "BRUSHED"]
_TYPE_3 = ["TIN", "NICKEL", "BRASS", "STEEL", "COPPER"]
_CONTAINER_1 = ["SM", "LG", "MED", "JUMBO", "WRAP"]
_CONTAINER_2 = ["CASE", "BOX", "BAG", "JAR", "PKG", "PACK", "CAN", "DRUM"]
_SEGMENTS = ["AUTOMOBILE", "BUILDING", "FURNITURE", "MACHINERY", "HOUSEHOLD"]
_PRIORITIES = ["1-URGENT", "2-HIGH", "3-MEDIUM", "4-NOT SPECIFIED", "5-LOW"]
_INSTRUCTIONS = ["DELIVER IN PERSON", "COLLECT COD", "NONE", "TAKE BACK RETURN"]
_MODES = ["REG AIR", "AIR", "RAIL", "SHIP", "TRUCK", "MAIL", "FOB"]

N_SUPPLIERS = 40
N_PARTS = 200
N_CUSTOMERS = 150
N_ORDERS = 1500

_FIRST_DAY = datetime.date(1992, 1, 1)
_STATUS_CUT = datetime.date(1995, 6, 17)


def _money(cents):
    return Decimal(cents).scaleb(-2)


def _text(rng, words):
    return " ".join(rng.choice(_WORDS) for _ in range(words))


def _phone(rng, nation_key):
    return "{}-{}-{}-{}".format(10 + nation_key, rng.randint(100, 999), rng.randint(100, 999), rng.randint(1000, 9999))


class _Line:
    """One lineitem before its order exists."""

    def __init__(self, part, supplier, quantity, discount, tax, ship, commit, receipt, mode, instruction):
        self.part = part
        self.supplier = supplier
        self.quantity = quantity
        self.discount = discount
        self.tax = tax
        self.ship = ship
        self.commit = commit
        self.receipt = receipt
        self.mode = mode
        self.instruction = instruction


def _random_line(rng, order_date, part, supplier, quantity=None):
    ship = order_date + datetime.timedelta(days=rng.randint(1, 121))
    return _Line(
        part,
        supplier,
        rng.randint(1, 50) if quantity is None else quantity,
        rng.randint(0, 10),
        rng.randint(0, 8),
        ship,
        order_date + datetime.timedelta(days=rng.randint(30, 90)),
        ship + datetime.timedelta(days=rng.randint(1, 30)),
        rng.choice(_MODES),
        rng.choice(_INSTRUCTIONS),
    )


def tpch_tables():
    """The eight TPC-H tables, {name: pyarrow.Table}."""
    rng = random.Random(SEED)

    region = {
        "r_regionkey": list(range(5)),
        "r_name": REGIONS,
        "r_comment": [_text(rng, 4) for _ in REGIONS],
    }
    nation = {
        "n_nationkey": list(range(25)),
        "n_name": [n for n, _ in NATIONS],
        "n_regionkey": [r for _, r in NATIONS],
        "n_comment": [_text(rng, 4) for _ in NATIONS],
    }

    # Suppliers: the first 32 cycle through the nations the queries name,
    # the rest are anywhere.
    supplier_nation = [_HOT[s % 8] if s < 32 else rng.randrange(25) for s in range(N_SUPPLIERS)]
    supplier = {
        "s_suppkey": [s + 1 for s in range(N_SUPPLIERS)],
        "s_name": ["Supplier#{:09d}".format(s + 1) for s in range(N_SUPPLIERS)],
        "s_address": [_text(rng, 2) for _ in range(N_SUPPLIERS)],
        "s_nationkey": supplier_nation,
        "s_phone": [_phone(rng, nk) for nk in supplier_nation],
        "s_acctbal": [_money(rng.randint(-99999, 999999)) for _ in range(N_SUPPLIERS)],
        # Query 16 leaves out the suppliers with a complaint on file.
        "s_comment": [
            "Customer care {} Complaints".format(_text(rng, 2)) if s % 9 == 4 else _text(rng, 5)
            for s in range(N_SUPPLIERS)
        ],
    }
    suppliers_by_nation = {}
    for s, nk in enumerate(supplier_nation):
        suppliers_by_nation.setdefault(nk, []).append(s + 1)

    # Parts.
    part = {name: [] for name in (
        "p_partkey", "p_name", "p_mfgr", "p_brand", "p_type", "p_size", "p_container", "p_retailprice", "p_comment"
    )}
    retail_cents = {}
    for i in range(N_PARTS):
        key = i + 1
        words = rng.sample(_COLORS, 5)
        if i % 10 == 7:
            words[0] = "forest"
        if i % 4 == 1 and "green" not in words:
            words[2] = "green"
        brand_12, brand_23, brand_34 = i % 25 == 5, i % 25 == 11, i % 25 == 17
        if i % 10 == 3:
            kind = "ECONOMY ANODIZED STEEL"
        elif i % 7 == 3:
            kind = "{} {} BRASS".format(rng.choice(_TYPE_1), rng.choice(_TYPE_2))
        else:
            kind = "{} {} {}".format(rng.choice(_TYPE_1), rng.choice(_TYPE_2), rng.choice(_TYPE_3))
        size = rng.randint(1, 50)
        if brand_12:
            size = rng.randint(1, 5)
        elif brand_23:
            size = rng.randint(1, 10)
        elif brand_34:
            size = rng.randint(1, 15)
        if i % 7 == 3:
            size = 15
        container = "{} {}".format(rng.choice(_CONTAINER_1), rng.choice(_CONTAINER_2))
        if brand_12:
            container = "SM " + rng.choice(["CASE", "BOX", "PACK", "PKG"])
        elif brand_23:
            container = "MED BOX" if (i // 25) % 2 == 0 else "MED " + rng.choice(["BAG", "PKG", "PACK"])
        elif brand_34:
            container = "LG " + rng.choice(["CASE", "BOX", "PACK", "PKG"])
        retail_cents[key] = 90000 + (key // 10) % 20001 + 100 * (key % 1000)
        part["p_partkey"].append(key)
        part["p_name"].append(" ".join(words))
        part["p_mfgr"].append("Manufacturer#{}".format(1 + i % 5))
        part["p_brand"].append("Brand#{}{}".format(1 + i % 5, 1 + (i // 5) % 5))
        part["p_type"].append(kind)
        part["p_size"].append(size)
        part["p_container"].append(container)
        part["p_retailprice"].append(_money(retail_cents[key]))
        part["p_comment"].append(_text(rng, 3))

    # Partsupp: four suppliers per part; a few rows are fixed below for query 20.
    offers = {}
    for i in range(N_PARTS):
        offers[i + 1] = [(i + 10 * j) % N_SUPPLIERS + 1 for j in range(4)]
    canadian = suppliers_by_nation[_NATION_KEY["CANADA"]]
    forest_parts = [i + 1 for i in range(N_PARTS) if i % 10 == 7][:4]
    forest_supplier = {}
    for n, key in enumerate(forest_parts):
        forest_supplier[key] = canadian[n % len(canadian)]
        if forest_supplier[key] not in offers[key]:
            offers[key][0] = forest_supplier[key]
    availqty = {}
    supplycost = {}
    for key in sorted(offers):
        for s in offers[key]:
            availqty[(key, s)] = rng.randint(1, 9999)
            supplycost[(key, s)] = rng.randint(100, 100000)
    for key, s in forest_supplier.items():
        availqty[(key, s)] = 9000
    partsupp = {name: [] for name in ("ps_partkey", "ps_suppkey", "ps_availqty", "ps_supplycost", "ps_comment")}
    for key in sorted(offers):
        for s in offers[key]:
            partsupp["ps_partkey"].append(key)
            partsupp["ps_suppkey"].append(s)
            partsupp["ps_availqty"].append(availqty[(key, s)])
            partsupp["ps_supplycost"].append(_money(supplycost[(key, s)]))
            partsupp["ps_comment"].append(_text(rng, 4))
    parts_of_supplier = {}
    for key in sorted(offers):
        for s in offers[key]:
            parts_of_supplier.setdefault(s, []).append(key)

    # Customers: most in the nations the queries name; a third of them
    # (every third key) never order.
    customer_nation = [_HOT[i % 8] if i % 5 != 4 else rng.randrange(25) for i in range(N_CUSTOMERS)]
    customer = {
        "c_custkey": [i + 1 for i in range(N_CUSTOMERS)],
        "c_name": ["Customer#{:09d}".format(i + 1) for i in range(N_CUSTOMERS)],
        "c_address": [_text(rng, 2) for _ in range(N_CUSTOMERS)],
        "c_nationkey": customer_nation,
        "c_phone": [_phone(rng, nk) for nk in customer_nation],
        "c_acctbal": [_money(rng.randint(-99999, 999999)) for _ in range(N_CUSTOMERS)],
        "c_mktsegment": [rng.choice(_SEGMENTS) for _ in range(N_CUSTOMERS)],
        "c_comment": [_text(rng, 5) for _ in range(N_CUSTOMERS)],
    }
    buyers = [i + 1 for i in range(N_CUSTOMERS) if (i + 1) % 3 != 0]
    nation_of_customer = {i + 1: nk for i, nk in enumerate(customer_nation)}

    # Orders and their lines.
    orders = []
    for _ in range(N_ORDERS):
        buyer = rng.choice(buyers)
        date = _FIRST_DAY + datetime.timedelta(days=rng.randrange(2406))
        lines = []
        for _ in range(rng.randint(1, 7)):
            near = suppliers_by_nation.get(nation_of_customer[buyer])
            supplier_key = rng.choice(near) if near and rng.random() < 0.35 else rng.randint(1, N_SUPPLIERS)
            lines.append(_random_line(rng, date, rng.choice(parts_of_supplier[supplier_key]), supplier_key))
        orders.append((buyer, date, lines))

    # Orders for the shapes the queries need.
    def at(year, month, day):
        return datetime.date(year, month, day)

    def buyer_at(n):
        return buyers[n % len(buyers)]

    def fixed(part_key, supplier_key, quantity, ship, commit, receipt, mode="TRUCK", instruction="NONE"):
        return _Line(part_key, supplier_key, quantity, 5, 4, ship, commit, receipt, mode, instruction)

    # Query 17: a part whose lines include one far below its average quantity.
    for i in range(N_PARTS):
        if i % 25 == 11 and (i // 25) % 2 == 0:
            key = i + 1
            s = offers[key][0]
            for chunk in ([30, 40, 45, 50], [35, 25, 48, 1]):
                date = at(1996, 2, 1)
                orders.append(
                    (buyer_at(i), date, [_random_line(rng, date, key, s, q) for q in chunk])
                )
    # Query 19: one line for each of the three brand and container groups.
    for i in range(N_PARTS):
        group = {5: 5, 11: 15, 17: 25}.get(i % 25)
        if group is not None:
            date = at(1995, 5, 1)
            line = _random_line(rng, date, i + 1, offers[i + 1][0], group)
            line.mode, line.instruction = "AIR", "DELIVER IN PERSON"
            orders.append((buyer_at(i), date, [line]))
    # Query 18: orders of more than 300 items.
    for n in range(12):
        date = at(1993 + n % 5, 1 + n % 12, 5)
        lines = []
        for _ in range(7):
            s = rng.randint(1, N_SUPPLIERS)
            lines.append(_random_line(rng, date, rng.choice(parts_of_supplier[s]), s, rng.randint(46, 50)))
        orders.append((buyer_at(n), date, lines))
    # Query 20: forest parts a Canadian supplier shipped in 1994.
    for key, s in forest_supplier.items():
        date = at(1994, 3, 1)
        lines = [
            fixed(key, s, q, at(1994, 4, 1 + q), at(1994, 4, 20), at(1994, 4, 25)) for q in (5, 6, 7)
        ]
        orders.append((buyer_at(key), date, lines))
    # Query 21: a Saudi supplier whose line is the only late one of its order.
    other = 1
    for n, s in enumerate(suppliers_by_nation[_NATION_KEY["SAUDI ARABIA"]]):
        date = at(1993, 2, 1)
        late = fixed(parts_of_supplier[s][0], s, 10, at(1993, 3, 1), at(1993, 3, 10), at(1993, 3, 20))
        early = fixed(parts_of_supplier[other][0], other, 10, at(1993, 3, 1), at(1993, 3, 10), at(1993, 3, 5))
        orders.append((buyer_at(n), date, [late, early]))
        # The same, with the other supplier late too: not counted.
        both = fixed(parts_of_supplier[other][0], other, 10, at(1993, 3, 1), at(1993, 3, 10), at(1993, 3, 25))
        orders.append((buyer_at(n + 10), date, [late, both]))

    order_columns = {
        name: []
        for name in (
            "o_orderkey", "o_custkey", "o_orderstatus", "o_totalprice", "o_orderdate", "o_orderpriority",
            "o_clerk", "o_shippriority", "o_comment",
        )
    }
    li = {
        name: []
        for name in (
            "l_orderkey", "l_partkey", "l_suppkey", "l_linenumber", "l_quantity", "l_extendedprice",
            "l_discount", "l_tax", "l_returnflag", "l_linestatus", "l_shipdate", "l_commitdate",
            "l_receiptdate", "l_shipinstruct", "l_shipmode", "l_comment",
        )
    }
    for n, (buyer, date, lines) in enumerate(orders):
        key = n + 1
        total = 0
        statuses = set()
        for number, line in enumerate(lines, start=1):
            extended = line.quantity * retail_cents[line.part]
            total += extended * (100 - line.discount) * (100 + line.tax) // 10000
            status = "F" if line.ship <= _STATUS_CUT else "O"
            statuses.add(status)
            flag = rng.choice(["R", "A"]) if line.receipt <= _STATUS_CUT else "N"
            li["l_orderkey"].append(key)
            li["l_partkey"].append(line.part)
            li["l_suppkey"].append(line.supplier)
            li["l_linenumber"].append(number)
            li["l_quantity"].append(_money(100 * line.quantity))
            li["l_extendedprice"].append(_money(extended))
            li["l_discount"].append(_money(line.discount))
            li["l_tax"].append(_money(line.tax))
            li["l_returnflag"].append(flag)
            li["l_linestatus"].append(status)
            li["l_shipdate"].append(line.ship)
            li["l_commitdate"].append(line.commit)
            li["l_receiptdate"].append(line.receipt)
            li["l_shipinstruct"].append(line.instruction)
            li["l_shipmode"].append(line.mode)
            li["l_comment"].append(_text(rng, 3))
        order_columns["o_orderkey"].append(key)
        order_columns["o_custkey"].append(buyer)
        order_columns["o_orderstatus"].append(statuses.pop() if len(statuses) == 1 else "P")
        order_columns["o_totalprice"].append(_money(total))
        order_columns["o_orderdate"].append(date)
        order_columns["o_orderpriority"].append(rng.choice(_PRIORITIES))
        order_columns["o_clerk"].append("Clerk#{:09d}".format(rng.randint(1, 100)))
        order_columns["o_shippriority"].append(0)
        # Query 13 leaves out the orders whose comment has "special ... requests".
        order_columns["o_comment"].append(
            "{} special {} requests".format(_text(rng, 2), _text(rng, 1)) if key % 13 == 0 else _text(rng, 5)
        )

    money = pa.decimal128(15, 2)
    i32, i64, text, day = pa.int32(), pa.int64(), pa.string(), pa.date32()

    def table(columns, types):
        return pa.table({name: pa.array(columns[name], type=t) for name, t in types})

    return {
        "region": table(region, [("r_regionkey", i32), ("r_name", text), ("r_comment", text)]),
        "nation": table(
            nation, [("n_nationkey", i32), ("n_name", text), ("n_regionkey", i32), ("n_comment", text)]
        ),
        "part": table(
            part,
            [
                ("p_partkey", i32), ("p_name", text), ("p_mfgr", text), ("p_brand", text), ("p_type", text),
                ("p_size", i32), ("p_container", text), ("p_retailprice", money), ("p_comment", text),
            ],
        ),
        "supplier": table(
            supplier,
            [
                ("s_suppkey", i32), ("s_name", text), ("s_address", text), ("s_nationkey", i32),
                ("s_phone", text), ("s_acctbal", money), ("s_comment", text),
            ],
        ),
        "partsupp": table(
            partsupp,
            [
                ("ps_partkey", i32), ("ps_suppkey", i32), ("ps_availqty", i32), ("ps_supplycost", money),
                ("ps_comment", text),
            ],
        ),
        "customer": table(
            customer,
            [
                ("c_custkey", i32), ("c_name", text), ("c_address", text), ("c_nationkey", i32),
                ("c_phone", text), ("c_acctbal", money), ("c_mktsegment", text), ("c_comment", text),
            ],
        ),
        "orders": table(
            order_columns,
            [
                ("o_orderkey", i64), ("o_custkey", i32), ("o_orderstatus", text), ("o_totalprice", money),
                ("o_orderdate", day), ("o_orderpriority", text), ("o_clerk", text), ("o_shippriority", i32),
                ("o_comment", text),
            ],
        ),
        "lineitem": table(
            li,
            [
                ("l_orderkey", i64), ("l_partkey", i32), ("l_suppkey", i32), ("l_linenumber", i32),
                ("l_quantity", money), ("l_extendedprice", money), ("l_discount", money), ("l_tax", money),
                ("l_returnflag", text), ("l_linestatus", text), ("l_shipdate", day), ("l_commitdate", day),
                ("l_receiptdate", day), ("l_shipinstruct", text), ("l_shipmode", text), ("l_comment", text),
            ],
        ),
    }


def _score(rng, count):
    """`count` distinct values in 0..100 with six decimals."""
    return [v / 1_000_000 for v in rng.sample(range(100_000_001), count)]


def h2o_groupby_tables(rows=2000, groups=8):
    """The h2o group-by table `x`: three string keys, three integer keys, two
    small integers and a score, as the generator of src/bench_data shapes
    them (k groups, `rows // k` values of id3 and id6)."""
    rng = random.Random(SEED + 1)
    n3 = max(rows // groups, 1)
    ids = {name: [] for name in ("id1", "id2", "id3", "id4", "id5", "id6", "v1", "v2")}
    for _ in range(rows):
        ids["id1"].append("id{:03d}".format(rng.randint(1, groups)))
        ids["id2"].append("id{:03d}".format(rng.randint(1, groups)))
        ids["id3"].append("id{:010d}".format(rng.randint(1, n3)))
        ids["id4"].append(rng.randint(1, groups))
        ids["id5"].append(rng.randint(1, groups))
        ids["id6"].append(rng.randint(1, n3))
        ids["v1"].append(rng.randint(1, 5))
        ids["v2"].append(rng.randint(1, 5))
    ids["v3"] = _score(rng, rows)
    i32, f64, text = pa.int32(), pa.float64(), pa.string()
    types = [
        ("id1", text), ("id2", text), ("id3", text), ("id4", i32), ("id5", i32), ("id6", i32),
        ("v1", i32), ("v2", i32), ("v3", f64),
    ]
    return {"x": pa.table({name: pa.array(ids[name], type=t) for name, t in types})}


def h2o_join_tables(rows=240):
    """The h2o join tables x, small, medium and big: every key of x has one
    partner in each of the others."""
    rng = random.Random(SEED + 2)
    k1 = max(rows // 40, 1)
    k2 = max(rows // 6, 1)
    i32, f64, text = pa.int32(), pa.float64(), pa.string()

    def labels(values):
        return ["id{}".format(v) for v in values]

    x1 = [rng.randint(1, k1) for _ in range(rows)]
    x2 = [rng.randint(1, k2) for _ in range(rows)]
    x3 = [rng.randint(1, rows) for _ in range(rows)]
    x = pa.table(
        {
            "id1": pa.array(x1, type=i32),
            "id2": pa.array(x2, type=i32),
            "id3": pa.array(x3, type=i32),
            "id4": pa.array(labels(x1), type=text),
            "id5": pa.array(labels(x2), type=text),
            "id6": pa.array(labels(x3), type=text),
            "v1": pa.array(_score(rng, rows), type=f64),
        }
    )
    small1 = list(range(1, k1 + 1))
    small = pa.table(
        {
            "id1": pa.array(small1, type=i32),
            "id4": pa.array(labels(small1), type=text),
            "v2": pa.array(_score(rng, k1), type=f64),
        }
    )
    medium2 = rng.sample(range(1, k2 + 1), k2)
    medium1 = [rng.randint(1, k1) for _ in range(k2)]
    medium = pa.table(
        {
            "id1": pa.array(medium1, type=i32),
            "id2": pa.array(medium2, type=i32),
            "id4": pa.array(labels(medium1), type=text),
            "id5": pa.array(labels(medium2), type=text),
            "v2": pa.array(_score(rng, k2), type=f64),
        }
    )
    big3 = rng.sample(range(1, rows + 1), rows)
    big1 = [rng.randint(1, k1) for _ in range(rows)]
    big2 = [rng.randint(1, k2) for _ in range(rows)]
    big = pa.table(
        {
            "id1": pa.array(big1, type=i32),
            "id2": pa.array(big2, type=i32),
            "id3": pa.array(big3, type=i32),
            "id4": pa.array(labels(big1), type=text),
            "id5": pa.array(labels(big2), type=text),
            "id6": pa.array(labels(big3), type=text),
            "v2": pa.array(_score(rng, rows), type=f64),
        }
    )
    return {"x": x, "small": small, "medium": medium, "big": big}
