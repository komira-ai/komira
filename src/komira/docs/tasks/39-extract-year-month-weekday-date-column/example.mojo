from komira import col, scan_csv


def main() raises:
    # The dates are YYYY-MM-DD, so the column reads as a Date; row 6 has no
    # date.
    with open("days.csv", "w") as f:
        f.write("id,d\n1,2026-10-01\n2,2026-10-03\n3,2026-11-15\n4,2026-12-25\n5,1969-12-28\n6,\n")
    var days = scan_csv("days.csv")

    # The weekday from the day count: dt.epoch("d") is the days since
    # 1970-01-01, a Thursday, so (days + 3) % 7 + 1 is the ISO weekday,
    # Monday 1 to Sunday 7. % takes the sign of the divisor, so the weekday
    # is right before 1970 too.
    var weekday = (col("d").dt.epoch("d").cast("int64") + 3) % 7 + 1
    var numbered = days.with_columns(weekday.alias("weekday"))
    print(numbered.select("id", "weekday").sort("id").collect())

    # The parts are ordinary columns: here, the rows that fall on a weekend.
    print(numbered.filter(col("weekday") >= 6).select("id").sort("id").collect())

    # The month and the week, as the date each starts on. print(result)
    # cannot show a Date column yet, so the table is written to a CSV file
    # and the file is printed.
    var starts = days.with_columns(
        col("d").dt.truncate("1mo").alias("month_start"), col("d").dt.truncate("1w").alias("monday")
    )
    starts.sort("id").sink_csv("starts.csv")
    with open("starts.csv", "r") as f:
        print(f.read(), end="")
