from komira import col, from_epoch, lit, scan_csv


def main() raises:
    # ISO text (YYYY-MM-DD) in a CSV file reads as a date column.
    with open("orders.csv", "w") as f:
        f.write(
            "id,order_date,ship_date\n1,2027-01-30,2027-02-02\n2,2028-02-27,2028-03-01\n3,2028-03-05,2028-03-05\n4,2026-12-30,2027-01-03\n"
        )
    var orders = scan_csv("orders.csv")

    # A date less a date is a duration, and dt.total_days() counts its days.
    var days = (col("ship_date") - col("order_date")).dt.total_days()
    print(orders.select(col("id"), days.alias("days")).sort("id").collect())

    # A date plus a number of days: dt.epoch("d") counts the days since
    # 1970-01-01, an Int32 that cast makes an Int64 to add to, and
    # from_epoch(..., "d") reads a count back as a date. Here the day three
    # days after each order, which a date column then compares with: the
    # orders that shipped later than that.
    var due = from_epoch(col("order_date").dt.epoch("d").cast("int64") + 3, "d")
    var late = orders.with_columns(due.alias("due")).filter(col("ship_date") > col("due"))
    print(late.select("id").sort("id").collect())

    # A constant date is ISO text in a column of its own, read by
    # str.to_date(), and shifts the same way. Here it starts a range: the
    # orders that shipped in the week from 2028-02-27, both ends counted.
    var in_week = (
        orders.with_columns(lit("2028-02-27").alias("start"))
        .with_columns(col("start").str.to_date())
        .with_columns(from_epoch(col("start").dt.epoch("d").cast("int64") + 7, "d").alias("end"))
    )
    print(in_week.filter(col("ship_date").is_between(col("start"), col("end"))).select("id").sort("id").collect())
