from komira import col, scan_csv, when


def main() raises:
    # Two versions of a small stock table, keyed by id. Row 5's old qty is
    # missing.
    with open("stock_old.csv", "w") as f:
        f.write("id,qty\n1,10\n2,5\n3,7\n5,\n")
    with open("stock_new.csv", "w") as f:
        f.write("id,qty\n2,5\n3,9\n4,3\n5,4\n")
    var stock_old = scan_csv("stock_old.csv")
    var stock_new = scan_csv("stock_new.csv")

    # A full join on the key lines the versions up; suffix names the new
    # version's columns. A row with no partner was removed or added, and a
    # row whose two values differ changed. != is NULL, not true, when one
    # side is NULL, so the last two tests catch a NULL against a number.
    var both = stock_old.join(stock_new, on="id", how="full", suffix="_new")
    var differs = (
        col("id").is_null()
        | col("id_new").is_null()
        | (col("qty") != col("qty_new"))
        | (col("qty").is_null() & col("qty_new").is_not_null())
        | (col("qty").is_not_null() & col("qty_new").is_null())
    )
    var kind = when(col("id_new").is_null()).then("removed").when(col("id").is_null()).then("added").otherwise("changed")
    print(
        both.filter(differs)
        .select(
            col("id").fill_null(col("id_new")).alias("key_id"),
            kind.alias("kind"),
            col("qty").alias("old_qty"),
            col("qty_new").alias("new_qty"),
        )
        .sort("key_id")
        .collect()
    )

    # != alone finds row 3 and misses row 5.
    var matched = stock_old.join(stock_new, on="id", suffix="_new")
    print(matched.filter(col("qty") != col("qty_new")).select("id").sort("id").collect())

    # An anti join on every column compares whole rows: the rows of one
    # version that the other does not hold.
    var columns: List[String] = ["id", "qty"]
    print(stock_old.join(stock_new, columns, how="anti").sort("id").collect())
    print(stock_new.join(stock_old, columns, how="anti").sort("id").collect())
