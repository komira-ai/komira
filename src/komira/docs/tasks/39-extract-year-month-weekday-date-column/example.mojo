from komira import col, scan_csv


def main() raises:
    # The dates are YYYY-MM-DD, so the column reads as a Date; row 8 has no
    # date.
    with open("days.csv", "w") as f:
        f.write(
            "id,d\n1,2026-10-01\n2,2026-10-03\n3,2026-11-15\n4,2026-12-25\n5,1969-12-28\n6,2027-01-04\n"
            + "7,2028-02-29\n8,\n"
        )
    var days = scan_csv("days.csv")

    # The parts from the day count: dt.epoch("d") is the days since
    # 1970-01-01, an Int32, cast to Int64 for the arithmetic below. 1970-01-01
    # was a Thursday, so (n + 3) % 7 + 1 is the ISO weekday, Monday 1 to
    # Sunday 7.
    var counted = days.with_columns(col("d").dt.epoch("d").cast("int64").alias("n"))
    var n = col("n")

    # The year, month and day of the count, as Howard Hinnant's
    # civil_from_days computes them: the count is shifted to start on
    # 0000-03-01 and split into 400-year eras (era), the day of the era
    # (doe), the year of the era (yoe), counted from March, the day of that
    # year (doy) and its month from March (mp). Each step is a column of its
    # own, so each expression stays small.
    var parts = (
        counted.with_columns(((n + 719468) // 146097).alias("era"), ((n + 3) % 7 + 1).alias("weekday"))
        .with_columns((n + 719468 - col("era") * 146097).alias("doe"))
        .with_columns(
            ((col("doe") - col("doe") // 1460 + col("doe") // 36524 - col("doe") // 146096) // 365).alias("yoe")
        )
        .with_columns((col("doe") - (365 * col("yoe") + col("yoe") // 4 - col("yoe") // 100)).alias("doy"))
        .with_columns(((5 * col("doy") + 2) // 153).alias("mp"))
        .with_columns(
            (col("yoe") + col("era") * 400 + (col("mp") + 2) // 12).alias("year"),
            ((col("mp") + 2) % 12 + 1).alias("month"),
            (col("doy") - (153 * col("mp") + 2) // 5 + 1).alias("day"),
        )
    )
    print(parts.select("id", "year", "month", "day", "weekday").sort("id").collect())

    # The parts are ordinary columns: here, the rows that fall on a weekend.
    print(parts.filter(col("weekday") >= 6).select("id").sort("id").collect())
