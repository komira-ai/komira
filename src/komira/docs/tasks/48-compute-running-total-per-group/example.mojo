from komira import col, scan_csv


def main() raises:
    # Sales per store and day, not in order. South sells twice on day 2, and
    # north's day 4 has no amount.
    with open("sales.csv", "w") as f:
        f.write("store,day,amount\nnorth,2,30\nsouth,1,5\nnorth,1,10\nsouth,2,15\nnorth,3,20\nsouth,2,25\nnorth,4,\n")
    var sales = scan_csv("sales.csv")

    # The same rows under other names, to pair each row with the rows of its
    # store that come up to it.
    var earlier = sales.select(col("store").alias("e_store"), col("day").alias("e_day"), col("amount").alias("e_amount"))

    # One running total per store: each row paired with the rows of its store
    # that come before it or are it, by day and then by amount, which breaks
    # the tie between south's two day-2 rows; then the paired amounts summed per
    # row. A row whose amount is NULL comes last on its day, as in SQL's
    # ascending order, so north's day-4 row pairs with itself.
    var up_to = (col("e_day") < col("day")) | (
        (col("e_day") == col("day")) & ((col("e_amount") <= col("amount")) | col("amount").is_null())
    )
    var running = (
        sales.join_where(earlier.copy(), col("e_store") == col("store"), up_to)
        .group_by("store", "day", "amount")
        .agg(col("e_amount").sum().alias("running"))
    )
    print(running.sort("store", "day", "amount").collect())

    # Pair each row with the rows up to its day only, and both of south's
    # day-2 rows get the total through day 2.
    var through_day = (
        sales.join_where(earlier.copy(), col("e_store") == col("store"), col("e_day") <= col("day"))
        .group_by("store", "day", "amount")
        .agg(col("e_amount").sum().alias("through_day"))
    )
    print(through_day.sort("store", "day", "amount").collect())
