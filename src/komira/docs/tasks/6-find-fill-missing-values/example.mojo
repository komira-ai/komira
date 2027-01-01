from komira import Expr, col, scan_csv, when


def missing(name: String) -> Expr:
    """1 where the column `name` is NULL, else 0, as an int64 to sum."""
    return when(col(name).is_null()).then(1).otherwise(0).cast("int64")


def main() raises:
    # A small CSV file: an empty field reads as NULL.
    with open("readings.csv", "w") as f:
        f.write("id,city,score,qty\n1,Oslo,12.5,3\n2,,8.0,\n3,Lima,,\n4,Rome,,\n")
    var readings = scan_csv("readings.csv")

    # is_null finds the rows with a missing value.
    print(readings.filter(col("score").is_null()).select("id").sort("id").collect())

    # Summing a 1 for each NULL counts the missing values of each column.
    print(
        readings.select(
            missing("city").sum().alias("city_missing"),
            missing("score").sum().alias("score_missing"),
            missing("qty").sum().alias("qty_missing"),
        ).collect()
    )

    # fill_null puts a value where one is missing.
    print(
        readings.select(
            col("id"),
            col("city").fill_null("unknown").alias("city"),
            col("score").fill_null(0).alias("score"),
            col("qty").fill_null(0).alias("qty"),
        )
        .sort("id")
        .collect()
    )

    # A column that says whether a value is present.
    print(
        readings.select(col("id"), when(col("score").is_null()).then("no").otherwise("yes").alias("has_score"))
        .sort("id")
        .collect()
    )
