import komira
from komira import LazyFrame, col, concat, lit, scan_csv, when


def count_rule(rule: String, broken: LazyFrame) -> LazyFrame:
    """One row: the rule's name and the number of rows of `broken`. The count
    is a select of the aggregate alone, and the name is added after it."""
    return broken.select(komira.len().alias("bad")).with_columns(lit(rule).alias("rule")).select("rule", "bad")


def main() raises:
    # A missing age, an id used twice, ages outside 0..120, and one at 120.
    # The empty cell is read as NULL.
    with open("people.csv", "w") as f:
        f.write("id,name,age\n1,Ana,34\n2,Bo,\n3,Cy,29\n3,Di,150\n5,Eva,41\n6,Ed,-2\n7,Flo,120\n")
    var people = scan_csv("people.csv")

    # One count per rule, of the rows that break it; 0 means the rule holds.
    # is_between is NULL for a NULL age, which filter does not keep, so the
    # nulls are counted by a rule of their own.
    var in_range = col("age").is_between(0, 120)
    var repeated = people.group_by("id").agg(komira.len().alias("n")).filter(col("n") > 1)
    var checks = concat(
        [
            count_rule("name is null", people.filter(col("name").is_null())),
            count_rule("age is null", people.filter(col("age").is_null())),
            count_rule("age outside 0..120", people.filter(~in_range)),
            count_rule("id repeated", repeated),
        ]
    )
    var result = when(col("bad") == 0).then("ok").otherwise("FAIL")
    print(checks.select(col("rule"), result.alias("result"), col("bad")).sort("rule").collect())

    # The rows that break the null and range rules, not just their count.
    var broken = people.filter(col("name").is_null() | col("age").is_null() | ~in_range)
    print(broken.sort("id", "name").collect())

    # The rows whose id is used more than once, from a window count.
    print(people.filter(komira.len().over("id") > 1).sort("id", "name").collect())
