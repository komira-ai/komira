from komira import col, scan_csv, when


def main() raises:
    # Ten order totals, two of them far from the rest.
    with open("orders.csv", "w") as f:
        f.write("id,total\n1,10\n2,12\n3,11\n4,13\n5,12\n6,11\n7,10\n8,95\n9,12\n10,-40\n")
    var orders = scan_csv("orders.csv")

    # The mean and the population standard deviation, std(ddof=0), in one
    # row, put beside every order by a cross join.
    var stats = orders.select(col("total").mean().alias("mean"), col("total").std(ddof=0).alias("sd"))
    var scored = orders.join(stats, how="cross")

    # A z-score rule: flag a value more than 1.5 standard deviations from the
    # mean, that is not between mean - 1.5 * sd and mean + 1.5 * sd.
    var far = ~(col("total") - col("mean")).is_between(col("sd") * -1.5, col("sd") * 1.5)
    # The z-score in hundredths, rounded half up: // of two Float64s is the
    # floor of their quotient. Then written as text with two decimals.
    var h = ((col("total") - col("mean")) * 100.0 + col("sd") * 0.5) // col("sd")
    var flagged = scored.filter(far).with_columns(h.cast("int64").alias("h"))
    var size = when(col("h") < 0).then(col("h") * -1).otherwise(col("h"))
    var z = (
        when(col("h") < 0).then("-").otherwise("")
        + (size // 100).cast("string")
        + "."
        + when(size % 100 < 10).then("0").otherwise("")
        + (size % 100).cast("string")
    )
    print(flagged.select(col("id"), col("total"), z.alias("z")).sort("id").collect())

    # The same rule with a cut-off of 3: no value is that far, so the result
    # has its columns and no row.
    var very_far = ~(col("total") - col("mean")).is_between(col("sd") * -3.0, col("sd") * 3.0)
    print(scored.filter(very_far).select("id", "total").sort("id").collect())

    # The quartiles, interpolated linearly as SQL's quantile_cont: Q1 is 10.25
    # and Q3 is 12.
    var quartiles = orders.select(
        col("total").quantile(0.25, interpolation="linear").alias("q1"),
        col("total").quantile(0.75, interpolation="linear").alias("q3"),
    )
    print(quartiles.collect())

    # The interquartile-range rule: flag a value below Q1 - 1.5 * IQR or above
    # Q3 + 1.5 * IQR, where the IQR is Q3 - Q1.
    var iqr = col("q3") - col("q1")
    var fenced = orders.join(quartiles, how="cross").filter(
        ~col("total").is_between(col("q1") - iqr * 1.5, col("q3") + iqr * 1.5)
    )
    print(fenced.select("id", "total").sort("id").collect())
