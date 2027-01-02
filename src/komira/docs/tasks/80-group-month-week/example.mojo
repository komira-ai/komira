import komira
from komira import LazyFrame, col, scan_csv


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
            "order_id,order_date,amount\n1,2027-01-01,10\n2,2027-01-06,20\n3,2027-01-07,5\n"
            + "4,2027-02-03,40\n5,2027-02-05,15\n6,2027-02-28,30\n"
        )
    var orders = scan_csv("orders.csv")

    # dt.truncate("1mo") cuts each date down to the first day of its month:
    # group by that date, count and sum, and sort the months.
    var by_month = (
        orders.with_columns(col("order_date").dt.truncate("1mo").alias("month_start"))
        .group_by("month_start")
        .agg(komira.len().alias("n"), col("amount").sum().alias("total"))
        .sort("month_start")
    )
    show(by_month, "by_month.csv")

    # dt.truncate("1w") cuts it down to the Monday of its week, which can
    # fall in the month or the year before.
    var by_week = (
        orders.with_columns(col("order_date").dt.truncate("1w").alias("week_start"))
        .group_by("week_start")
        .agg(komira.len().alias("n"), col("amount").sum().alias("total"))
        .sort("week_start")
    )
    show(by_week, "by_week.csv")
