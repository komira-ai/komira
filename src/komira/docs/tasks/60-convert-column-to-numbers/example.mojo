from komira import col, scan_csv


def main() raises:
    # count and level hold text that is not a number, so both read as str;
    # sensor d has empty fields, which read as NULL.
    with open("readings.csv", "w") as f:
        f.write("sensor,count,level\na,12,12.5\nb,oops,n/a\nc,7,7\nd,,\ne,3,4.5\n")
    var readings = scan_csv("readings.csv")
    print(readings.sort("sensor").collect())

    # cast with strict=False turns each value that is not a number into NULL.
    var numbers = readings.with_columns(
        col("count").cast("int64", strict=False),
        col("level").cast("float64", strict=False),
    )
    print(numbers.sort("sensor").collect())

    # The converted columns are numbers, so they aggregate: NULLs are skipped.
    print(numbers.select(col("count").sum().alias("count_sum"), col("level").mean().alias("level_mean")).collect())

    # A float64 reads a fraction and an exponent too: 2.5 and 1e3 are
    # numbers, as in polars.
    with open("raw.csv", "w") as f:
        f.write("sensor,reading\na,12\nb,oops\nc,2.5\nd,\ne,1e3\n")
    var raw = scan_csv("raw.csv").with_columns(col("reading").cast("float64", strict=False))
    print(raw.sort("sensor").collect())

    # Without strict=False, a value that is not a number fails the query.
    try:
        print(readings.with_columns(col("count").cast("int64")).collect())
    except e:
        print(e)
