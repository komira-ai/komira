import komira
from komira import col, scan_csv


def main() raises:
    with open("visits.csv", "w") as f:
        f.write("visit_id,city\n1,Oslo\n2,Lima\n3,Oslo\n4,Pune\n5,Lima\n6,Oslo\n7,Rome\n")
    var visits = scan_csv("visits.csv")

    # group_by the column and count the rows of each group with komira.len().
    var counts = visits.group_by("city").agg(komira.len().alias("n"))
    print(counts.sort("city").collect())

    # The most common first. Pune and Rome both appear once, so the city is a
    # second sort key, upwards while n goes downwards: n is ranked from the
    # top into a column to sort by, which select then drops.
    var ranked = counts.with_columns(col("n").rank("dense", descending=True).alias("place"))
    print(ranked.sort("place", "city").select("city", "n").collect())

    # komira.len() counts every row; the distinct values are the rows of the
    # column after unique().
    print(visits.select(komira.len().alias("visits")).collect())
    print(visits.select("city").unique().select(komira.len().alias("cities")).collect())
