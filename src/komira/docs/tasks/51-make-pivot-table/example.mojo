from komira import col, scan_csv, when


def main() raises:
    # south sells only caps, a product the tables below do not list.
    with open("sales.csv", "w") as f:
        f.write("region,product,amount\neast,pen,10\neast,ink,5\nwest,pen,7\nwest,pen,3\nnorth,ink,9\nsouth,cap,4\n")
    var sales = scan_csv("sales.csv")

    # One row per region and one column per listed product: each column sums
    # the amounts of its product, and otherwise(0) makes a pair that never
    # occurs 0.
    var sums = sales.group_by("region").agg(
        when(col("product") == "pen").then(col("amount")).otherwise(0).sum().alias("pen"),
        when(col("product") == "ink").then(col("amount")).otherwise(0).sum().alias("ink"),
    )
    print(sums.sort("region").collect())

    # count instead of sum: otherwise(None) leaves the other products' amounts
    # NULL, which count skips.
    var counts = sales.group_by("region").agg(
        when(col("product") == "pen").then(col("amount")).otherwise(None).count().alias("pen"),
        when(col("product") == "ink").then(col("amount")).otherwise(None).count().alias("ink"),
    )
    print(counts.sort("region").collect())

    # NULL for a pair that never occurs, as SQL's PIVOT gives: the sum where
    # the count is not 0.
    var both = sales.group_by("region").agg(
        when(col("product") == "pen").then(col("amount")).otherwise(None).sum().alias("pen_sum"),
        when(col("product") == "pen").then(col("amount")).otherwise(None).count().alias("pen_n"),
        when(col("product") == "ink").then(col("amount")).otherwise(None).sum().alias("ink_sum"),
        when(col("product") == "ink").then(col("amount")).otherwise(None).count().alias("ink_n"),
    )
    var pivot = both.select(
        col("region"),
        when(col("pen_n") > 0).then(col("pen_sum")).otherwise(None).alias("pen"),
        when(col("ink_n") > 0).then(col("ink_sum")).otherwise(None).alias("ink"),
    )
    print(pivot.sort("region").collect())
