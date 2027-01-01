from komira import col, scan_csv


def main() raises:
    with open("sales.csv", "w") as f:
        f.write("region,rep,amount\neast,Ana,120\neast,Bo,80\nwest,Cy,50\nwest,Di,150\nwest,Ed,100\nnorth,Flo,200\n")
    var sales = scan_csv("sales.csv")

    # sum() inside over is each row's group total, beside the row.
    var shares = sales.with_columns(col("amount").sum().over("region").alias("total"))

    # A whole percent, rounded half up with integers alone:
    # (200 * amount + total) // (2 * total).
    var pct = (col("amount") * 200 + col("total")) // (col("total") * 2)
    print(shares.with_columns(pct.alias("pct")).sort("region", "rep").collect())

    # One decimal: the percent in tenths, as an integer, written as text with a
    # point before its last digit.
    var tenths = (col("amount") * 2000 + col("total")) // (col("total") * 2)
    var text = (tenths // 10).cast("string") + "." + (tenths % 10).cast("string")
    print(shares.select(col("region"), col("rep"), text.alias("pct")).sort("region", "rep").collect())

    # sum() without over is the grand total: each row's percent of all.
    var grand = sales.with_columns(col("amount").sum().alias("grand"))
    var pct_of_all = (col("amount") * 200 + col("grand")) // (col("grand") * 2)
    print(grand.select(col("rep"), col("amount"), pct_of_all.alias("pct_of_all")).sort("rep").collect())
