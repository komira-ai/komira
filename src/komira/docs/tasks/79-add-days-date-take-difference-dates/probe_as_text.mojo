from komira import col, from_epoch, scan_csv


def main() raises:
    # A shifted date written as ISO text, to print it: a cast of a date to a
    # string is not in the Mojo package yet, and print(result) cannot show a
    # date cell.
    with open("orders.csv", "w") as f:
        f.write("id,order_date\n1,2027-01-30\n")
    var week_on = from_epoch(col("order_date").dt.epoch("d").cast("int64") + 7, "d")
    print(scan_csv("orders.csv").select(col("id"), week_on.cast("string").alias("week_on")).collect())
