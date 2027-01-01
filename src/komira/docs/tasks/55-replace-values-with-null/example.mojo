import komira
from komira import Expr, col, scan_csv, when


def nulled(column: String, placeholders: List[String]) -> Expr:
    """The column, NULL where it equals one of `placeholders`: one == per
    placeholder, joined with |, inside when/then/otherwise."""
    var found = col(column) == placeholders[0]
    for i in range(1, len(placeholders)):
        found = found | (col(column) == placeholders[i])
    return when(found).then(None).otherwise(col(column)).alias(column)


def main() raises:
    # -1 and -99 stand for a missing score, and N/A, n/a and - for a missing
    # text.
    with open("contacts.csv", "w") as f:
        f.write("name,city,phone,score\nAna,Oslo,555-0101,8\nBo,N/A,n/a,-1\nCy,Lima,555-0103,6\nDi,N/A,-,-99\n")
    var contacts = scan_csv("contacts.csv")

    # when(the value is the placeholder).then(None), otherwise the value.
    var one = contacts.with_columns(when(col("score") == -1).then(None).otherwise(col("score")).alias("score"))
    print(one.select("name", "score").sort("name").collect())

    # Several placeholders at once: one condition joined with |, here for
    # each text column from a list of spellings.
    var score = when((col("score") == -1) | (col("score") == -99)).then(None).otherwise(col("score"))
    var spellings: List[String] = ["N/A", "n/a", "-"]
    var clean = contacts.with_columns(nulled("city", spellings), nulled("phone", spellings), score.alias("score"))
    print(clean.sort("name").collect())

    # The NULLs are real: count, min and sum skip them, where min over the
    # placeholders finds -99.
    var summary = contacts.select(
        komira.len().alias("n_rows"),
        score.count().alias("n_scores"),
        col("score").min().alias("min_raw"),
        score.min().alias("min_score"),
        score.sum().alias("total"),
    )
    print(summary.collect())
