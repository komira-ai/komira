import komira
from komira import col, scan_csv


def main() raises:
    with open("sizes.csv", "w") as f:
        f.write("size\nS\nM\nL\n")
    with open("colors.csv", "w") as f:
        f.write("color,code\nred,1\nblue,2\n")
    var sizes = scan_csv("sizes.csv")
    var colors = scan_csv("colors.csv")

    # how="cross" pairs every row of one frame with every row of the other,
    # and takes no keys: 3 sizes and 2 colors give 6 rows.
    var pairs = sizes.join(colors, how="cross")
    print(pairs.sort("size", "color").collect())
    print(pairs.select(komira.len().alias("n")).collect())

    # When one side is empty, so is the cross join: no color has code 5.
    var none = colors.filter(col("code") == 5).select("color")
    print(sizes.join(none, how="cross").select(komira.len().alias("n")).collect())
