from komira import col, scan_csv


def main() raises:
    # Sales per day.
    with open("sales.csv", "w") as f:
        f.write("day_no,sales\n1,10\n2,20\n3,60\n4,40\n5,50\n")
    var sales = scan_csv("sales.csv")

    # The same rows under other names, to pair each day with the days of its
    # window.
    var window = sales.select(col("day_no").alias("w_day"), col("sales").alias("w_sales"))

    # Each day paired with itself and the two days before it, then the paired
    # sales averaged per day. The first days average over the days there are;
    # count says how many each average read.
    var rolled = (
        sales.join_where(window, col("w_day") <= col("day_no"), col("w_day") >= col("day_no") - 2)
        .group_by("day_no", "sales")
        .agg(col("w_sales").mean().alias("avg3"), col("w_sales").count().alias("n"))
    )
    print(rolled.select("day_no", "sales", "avg3").sort("day_no").collect())

    # Keep the days whose window is full to average over exactly three days.
    print(rolled.filter(col("n") == 3).select("day_no", "n", "avg3").sort("day_no").collect())
