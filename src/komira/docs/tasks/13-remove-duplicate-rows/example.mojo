import komira
from komira import col, scan_csv


def main() raises:
    # Rows 1 and 2 are each written twice.
    with open("people.csv", "w") as f:
        f.write("id,name,city\n1,Ana,Oslo\n2,Bo,Rome\n1,Ana,Oslo\n3,Cy,Oslo\n2,Bo,Rome\n4,Ana,Lima\n")
    var people = scan_csv("people.csv")

    # unique() drops the rows that are equal on every column.
    print(people.unique().sort("id").collect())

    # One row per name: rank the rows of each name by id, highest first, and
    # keep rank 1. unique() comes first: once the copies are gone the ids of
    # a name are distinct, so the "min" rank numbers its rows 1, 2, ... The
    # rank is a column first, and the filter reads that column.
    var newest = people.unique().with_columns(col("id").rank("min", descending=True).over("name").alias("place"))
    print(newest.filter(col("place") == 1).select("id", "name", "city").sort("name").collect())

    # Or lowest first: the row with the lowest id of each name is kept.
    var oldest = people.unique().with_columns(col("id").rank("min").over("name").alias("place"))
    print(oldest.filter(col("place") == 1).select("id", "name", "city").sort("id").collect())

    # Keep only the rows that no other row equals: keep="none" drops every
    # row that has a copy.
    print(people.unique(keep="none").sort("id").collect())

    # How many rows are left once the copies are dropped.
    print(people.unique().select(komira.len().alias("rows_kept")).collect())

    # Only the names: select the column first.
    print(people.select("name").unique().sort("name").collect())
