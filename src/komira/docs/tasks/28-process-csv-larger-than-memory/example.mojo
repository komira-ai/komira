import komira
from komira import col, scan_csv, scan_parquet


def main() raises:
    # A stand-in for a big file: 5000 sales rows, id,city,amount.
    var cities: List[String] = ["Oslo", "Lima", "Pune"]
    var text = String("id,city,amount\n")
    for i in range(1, 5001):
        text += String(i) + "," + cities[i % 3] + "," + String(i % 50) + "\n"
    with open("sales.csv", "w") as f:
        f.write(text)

    # scan_csv reads nothing: the frame is a plan. The filter and the group-by
    # run in the engine when the frame is collected, and only the answer, one
    # row per city, reaches the program.
    var sales = scan_csv("sales.csv")
    var totals = sales.filter(col("amount") >= 10).group_by("city").agg(
        komira.len().alias("n"), col("amount").sum().alias("total")
    )
    print(totals.sort("city").collect())

    # An answer too big to hold goes to a file instead: sink_parquet writes
    # the rows the frame gives, and a later frame reads the file.
    sales.filter(col("amount") >= 40).select("id", "amount").sink_parquet("big.parquet")
    print(scan_parquet("big.parquet").select(komira.len().alias("rows"), col("amount").sum().alias("total")).collect())
