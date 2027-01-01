from komira import col, scan_csv


def main() raises:
    # A parsed date written back as ISO text, to print it: a cast of a date to
    # a string is not in the Mojo package yet, and print(result) cannot show
    # a date cell.
    with open("orders.csv", "w") as f:
        f.write("id,shipped\n1,09/18/2026\n")
    var parsed = scan_csv("orders.csv").with_columns(col("shipped").str.to_date("%m/%d/%Y"))
    print(parsed.with_columns(col("shipped").cast("string")).collect())
