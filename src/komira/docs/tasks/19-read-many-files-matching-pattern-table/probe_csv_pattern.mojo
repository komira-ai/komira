from komira import scan_csv


def main() raises:
    # The form komira does not have yet: a pattern in the path of scan_csv,
    # read as every CSV file it matches. It must raise the line of
    # probe_csv_pattern.error.txt.
    with open("sales_jan.csv", "w") as f:
        f.write("id,name,amt\n1,a,2.5\n2,b,3.5\n")
    with open("sales_feb.csv", "w") as f:
        f.write("id,name,amt\n3,c,1.5\n")
    print(scan_csv("sales_*.csv").sort("id").collect())
