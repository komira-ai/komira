from komira import col, scan_csv, when


def main() raises:
    # Prices are whole numbers of cents.
    with open("items.csv", "w") as f:
        f.write("name,price,qty\nana,1050,4\nbo,325,9\ncy,800,16\n")
    var items = scan_csv("items.csv")

    # A function of a column is an expression, and the engine computes it for
    # every value of the column.
    var applied = items.with_columns(
        col("name").str.to_uppercase().alias("shout"),
        col("name").str.len_chars().alias("letters"),
        (col("price") * 2).alias("double_price"),
        (col("price") // 100).alias("euros"),
        when(col("price") > 500).then("high").otherwise("low").alias("band"),
    )
    print(applied.sort("name").collect())

    # The same expressions can filter rows, or feed an aggregate.
    print(items.filter(col("name").str.len_chars() > 2).select("name").sort("name").collect())
    print(
        items.select(
            (col("price") * col("qty")).sum().alias("total"),
            col("name").str.len_chars().max().alias("longest"),
        ).collect()
    )
