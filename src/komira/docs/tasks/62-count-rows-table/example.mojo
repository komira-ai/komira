import komira
from komira import col, scan_csv


def main() raises:
    # Item 3 has no score: the empty field reads as NULL.
    with open("items.csv", "w") as f:
        f.write("id,region,score\n1,east,9\n2,west,7\n3,east,\n4,north,5\n5,west,8\n")
    var items = scan_csv("items.csv")

    # select(komira.len()) counts the rows in the engine: one row, one count.
    print(items.select(komira.len().alias("n")).collect())

    # col(...).count() counts the values that are not NULL, so beside the row
    # count it shows the missing score.
    print(items.select(komira.len().alias("n"), col("score").count().alias("scored")).collect())

    # The rows that match a condition: filter, then count.
    print(items.filter(col("score") >= 7).select(komira.len().alias("high")).collect())

    # Per group: one row per key with its count.
    print(items.group_by("region").agg(komira.len().alias("n")).sort("region").collect())

    # The count as a Mojo Int, read from the one cell of the answer.
    var counted = items.select(komira.len().alias("n")).collect()
    var n = Int(counted.table().value_i64(0, 0))
    print("items:", n)

    # A collected Result knows its rows too, but it holds every row it counts.
    print("rows in the result:", items.collect().num_rows())
