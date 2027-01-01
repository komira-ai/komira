from komira import col, scan_csv, when


def main() raises:
    # Daily sales, one row per step t.
    with open("sales.csv", "w") as f:
        f.write("t,sales\n1,10\n2,13\n3,13\n4,9\n")
    var sales = scan_csv("sales.csv")
    var other = sales.select(col("t").alias("o_t"), col("sales").alias("o_sales"))

    # The step before each t is the largest t below it, and the step after it
    # the smallest above it: join_where pairs each row with the rows before
    # it (or after it), and group_by keeps the nearest. The first row has no
    # step before it and the last none after, so each is joined back with
    # how="left", which gives NULL where there is none.
    var before = sales.join_where(other, col("o_t") < col("t")).group_by("t").agg(col("o_t").max().alias("prev_t"))
    var after = sales.join_where(other, col("o_t") > col("t")).group_by("t").agg(col("o_t").min().alias("next_t"))
    var prev = sales.select(col("t").alias("prev_t"), col("sales").alias("prev"))
    var nxt = sales.select(col("t").alias("next_t"), col("sales").alias("nxt"))
    var steps = (
        sales.join(before, on="t", how="left")
        .join(after, on="t", how="left")
        .join(prev, on="prev_t", how="left")
        .join(nxt, on="next_t", how="left")
    )

    # The change from the previous row is the value less the previous one.
    print(
        steps.select(col("t"), col("sales"), col("prev"), col("nxt"), (col("sales") - col("prev")).alias("change"))
        .sort("t")
        .collect()
    )

    # The change as a whole percent of the previous value, rounded half up
    # with integers alone, and the direction as a word.
    var pct = ((col("sales") - col("prev")) * 200 + col("prev")) // (col("prev") * 2)
    var direction = (
        when(col("prev").is_null())
        .then("first")
        .when(col("sales") > col("prev"))
        .then("up")
        .when(col("sales") < col("prev"))
        .then("down")
        .otherwise("same")
    )
    print(steps.select(col("t"), col("sales"), pct.alias("pct"), direction.alias("direction")).sort("t").collect())
