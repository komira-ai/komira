from komira import col, scan_csv


def main() raises:
    with open("readings.csv", "w") as f:
        f.write("id,reading\n1,5\n2,10\n3,19\n")
    print(scan_csv("readings.csv").filter(col("reading") >= 10).sort("id").collect())
