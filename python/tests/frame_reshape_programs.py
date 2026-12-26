"""The frame programs of `unique`, `drop_nulls`, `unpivot` and `concat`,
written with komira.pl: the programs of node/tests/reshape_programs.ts, whose
header says what each is held to. test_frame_plan_goldens.py holds their plans
to the goldens the TypeScript programs encode to, and
test_frame_reshape_run.py their answers to the ones the TypeScript programs
give."""

import komira.pl as kpl

c = kpl.col

# The programs by name, in name order.
RESHAPE_PROGRAMS = {
    "concat": lambda t: kpl.concat(
        [
            t.filter(c("fare") > 12).select("id", "zone"),
            t.filter(c("fare").is_null()).select("id", "zone"),
            t.filter(c("fare") > 20).select("id", "zone"),
        ]
    ),
    "drop_nulls": lambda t: t.drop_nulls(),
    "drop_nulls_sorted": lambda t: t.sort("id", descending=True).drop_nulls("tip").select("id", "tip"),
    "drop_nulls_subset": lambda t: t.drop_nulls(["fare", "passengers"]),
    "empty_concat": lambda t: kpl.concat(
        [t.filter(c("id") < 0).select("id", "fare"), t.filter(c("id") > 10).select("id", "fare")]
    ),
    "empty_concat_all": lambda t: kpl.concat([t.filter(c("id") < 0), t.filter(c("id") > 99)]),
    "empty_drop_nulls": lambda t: t.filter(c("id") < 0).drop_nulls(),
    "empty_unique": lambda t: t.filter(c("id") < 0).unique(),
    "empty_unique_none": lambda t: t.filter(c("id") < 0).unique("zone", keep="none"),
    "empty_unique_subset": lambda t: t.filter(c("id") < 0).unique("zone"),
    "empty_unpivot": lambda t: t.filter(c("id") < 0).unpivot(["fare", "tip"], index="id"),
    "unique": lambda t: t.select("zone", "paid").unique(),
    "unique_none": lambda t: t.select("id", "passengers").unique("passengers", keep="none"),
    "unique_sorted": lambda t: t.sort("id").select("id", "passengers").unique([c("passengers"), "id"]),
    "unique_subset": lambda t: t.select(
        "passengers", c("id").max().over("passengers").alias("last")
    ).unique("passengers"),
    "unpivot": lambda t: t.unpivot(["fare", "tip"], index="id"),
    "unpivot_all": lambda t: t.select("id", "passengers").unpivot(),
    "unpivot_mixed": lambda t: t.select("id", "paid", c("fare").is_null().alias("free")).unpivot(
        ["paid", "free"], index=["id"]
    ),
    "unpivot_named": lambda t: t.unpivot(
        "zone", index=["id", "paid"], variable_name="what", value_name="said"
    ),
}

# The programs whose rows come in the order they set; the rest have none.
ORDERED = {"drop_nulls_sorted"}
