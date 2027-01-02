from komira import LazyFrame, col, from_epoch, lit, scan_csv


def show(frame: LazyFrame, path: String) raises:
    # print(result) cannot show a Date column yet, so the table is written
    # to a CSV file and the file is printed.
    frame.sink_csv(path)
    with open(path, "r") as f:
        print(f.read(), end="")


def main() raises:
    # ISO dates (YYYY-MM-DD) in a CSV file read as a Date column.
    with open("orders.csv", "w") as f:
        f.write(
            "id,item,order_date,amount\n1,pen,2026-09-01,12\n2,ink,2026-09-03,30\n3,pad,2026-09-05,25\n"
            + "4,pen,2026-09-07,12\n5,cap,2026-09-10,8\n6,ink,2026-09-12,30\n"
        )
    var orders = scan_csv("orders.csv")

    # The bounds are dates too: ISO text in columns of their own, read by
    # str.to_date().
    var bounded = (
        orders.with_columns(lit("2026-09-03").alias("start"), lit("2026-09-07").alias("end"))
        .with_columns(col("start").str.to_date(), col("end").str.to_date())
    )

    # is_between keeps both ends by default.
    var inside = bounded.filter(col("order_date").is_between(col("start"), col("end")))
    show(inside.select("id", "item", "order_date").sort("id"), "inside.csv")

    # closed="left" is the half-open range: from a date up to, not including,
    # the date seven days later (from_epoch of its day count plus 7).
    var week = (
        orders.with_columns(lit("2026-09-05").alias("start"))
        .with_columns(col("start").str.to_date())
        .with_columns(from_epoch(col("start").dt.epoch("d").cast("int64") + 7, "d").alias("end"))
        .filter(col("order_date").is_between(col("start"), col("end"), closed="left"))
    )
    print(week.select("id").sort("id").collect())

    # Or two comparisons, both given to filter, which keeps the rows where
    # every one holds.
    var window = bounded.filter(col("order_date") >= col("start"), col("order_date") < col("end"))
    print(window.select("id", "item").sort("id").collect())
