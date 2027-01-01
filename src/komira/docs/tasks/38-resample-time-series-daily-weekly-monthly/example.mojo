import komira
from komira import col, scan_csv


def main() raises:
    # The dates are YYYY-MM-DD, so the column reads as a Date.
    with open("sales.csv", "w") as f:
        f.write(
            "sold_on,amount\n2026-10-01,10.5\n2026-10-01,4.5\n2026-10-02,20.0\n2026-10-05,7.5\n2026-10-07,8.5\n"
            + "2026-10-31,4.0\n2026-11-02,6.5\n2026-11-03,9.5\n"
        )
    var sales = scan_csv("sales.csv")

    # dt.truncate cuts each date down to the start of its day ("1d"), its
    # week from Monday ("1w") or its month ("1mo"). Group by that bucket,
    # aggregate, and sort the buckets by date.
    var units: List[String] = ["1d", "1w", "1mo"]
    for every in units:
        var buckets = (
            sales.with_columns(col("sold_on").dt.truncate(every).alias("bucket"))
            .group_by("bucket")
            .agg(col("amount").sum().alias("total"), komira.len().alias("n"))
            .sort("bucket")
        )
        # print(result) cannot show a Date column yet, so each table is
        # written to a CSV file and the file is printed.
        var path = "by_" + every + ".csv"
        buckets.sink_csv(path)
        with open(path, "r") as f:
            print(f.read(), end="")
