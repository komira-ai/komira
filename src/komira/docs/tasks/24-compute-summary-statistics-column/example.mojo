import komira
from komira import col, scan_csv


def main() raises:
    # A column with a missing value: every statistic skips it.
    with open("prices.csv", "w") as f:
        f.write("item,price\na,10\nb,20\nc,20\nd,30\ne,50\nf,\n")
    var prices = scan_csv("prices.csv")

    # A select of aggregates only gives one row, each statistic named with
    # alias. count() counts the values that are not NULL, len() the rows.
    print(
        prices.select(
            komira.len().alias("rows"),
            col("price").count().alias("n"),
            col("price").min().alias("lo"),
            col("price").max().alias("hi"),
            col("price").sum().alias("total"),
            col("price").mean().alias("mean"),
        ).collect()
    )

    # The median, the quartiles and the spread are Float64s. std and var are
    # the sample ones (ddof=1) unless ddof=0 asks for the population ones; a
    # quantile interpolates linearly, and says so.
    print(
        prices.select(
            col("price").median().alias("median"),
            col("price").quantile(0.25, interpolation="linear").alias("q1"),
            col("price").quantile(0.75, interpolation="linear").alias("q3"),
            col("price").std().alias("std"),
            col("price").var().alias("var"),
            col("price").var(ddof=0).alias("var_pop"),
        ).collect()
    )

    # The same statistics per group, in group_by(...).agg(...).
    with open("sales.csv", "w") as f:
        f.write("city,amount\nLyon,10\nLyon,30\nParis,5\nParis,15\nParis,40\n")
    var sales = scan_csv("sales.csv")
    print(
        sales.group_by("city")
        .agg(col("amount").count().alias("n"), col("amount").mean().alias("mean"), col("amount").median().alias("median"))
        .sort("city")
        .collect()
    )
