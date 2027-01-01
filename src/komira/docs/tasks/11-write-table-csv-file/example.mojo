from komira import col, scan_csv


def main() raises:
    # Order 2 has no amount: the empty field reads as NULL.
    with open("sales.csv", "w") as f:
        f.write("id,region,qty,amount\n1,north,2,2.5\n2,south,5,\n3,north,3,4.5\n4,east,1,1.0\n")
    var sales = scan_csv("sales.csv")

    # sink_csv runs the frame and writes its rows to the file: a header line,
    # then a line per row, a NULL as an empty cell.
    sales.filter(col("region") != "east").select("id", "region", "amount").sort("id").sink_csv("out.csv")
    with open("out.csv", "r") as f:
        print(f.read(), end="")

    # The file reads back as a table, the empty cell as NULL again.
    print(scan_csv("out.csv").sort("id").collect())

    # Any frame can be written: here the totals of each region.
    sales.group_by("region").agg(col("qty").sum()).sort("region").sink_csv("totals.csv")
    with open("totals.csv", "r") as f:
        print(f.read(), end="")
