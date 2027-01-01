import komira
from komira import col, scan_csv


def main() raises:
    # A small CSV file: the last fare is empty, so it reads as NULL.
    with open("trips.csv", "w") as f:
        f.write("id,city,km,fare\n1,Oslo,3,12.5\n2,Lima,8,20.0\n3,Oslo,5,7.5\n4,Rome,2,30.0\n5,Lima,11,\n")
    var trips = scan_csv("trips.csv")

    # The row count: komira.len() counts the rows.
    print(trips.select(komira.len().alias("n")).collect())

    # The first rows: sort, then head. Without the sort, head returns some
    # rows, not the first ones.
    print(trips.sort("id").head(2).collect())

    # The columns: head(0) returns no rows, and the result still names the
    # columns of the file and their types.
    var columns = trips.head(0).collect()
    print(columns)
    print(", ".join(columns.column_names()))

    # count() on a column counts the values that are not NULL, so it shows
    # the missing fare.
    print(trips.select(komira.len().alias("rows_total"), col("fare").count().alias("fare_values")).collect())
