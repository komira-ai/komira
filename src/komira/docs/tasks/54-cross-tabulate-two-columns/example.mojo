import komira
from komira import col, scan_csv, when


def main() raises:
    # One row per ticket. No api ticket is high, and no data ticket is low.
    with open("tickets.csv", "w") as f:
        f.write("team,priority\nweb,high\nweb,low\nweb,high\napi,low\napi,low\ndata,high\n")
    var tickets = scan_csv("tickets.csv")

    # One row per team and one column per listed priority, each counting the
    # team's tickets of that priority, with the team's total beside them.
    # otherwise(None) leaves the other priorities NULL, which count skips, so
    # a pair that never occurs counts 0.
    var table = tickets.group_by("team").agg(
        when(col("priority") == "high").then(1).otherwise(None).count().alias("high"),
        when(col("priority") == "low").then(1).otherwise(None).count().alias("low"),
        komira.len().alias("total"),
    )
    print(table.sort("team").collect())

    # The long form: one row per pair that occurs.
    var pairs = tickets.group_by("team", "priority").agg(komira.len().alias("n"))
    print(pairs.sort("team", "priority").collect())
