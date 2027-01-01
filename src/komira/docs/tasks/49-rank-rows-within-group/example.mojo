from komira import col, scan_csv


def main() raises:
    # ana and bo tie in north.
    with open("sales.csv", "w") as f:
        f.write("rep,region,amount\nana,north,100\nbo,north,100\ncy,north,70\ndi,south,90\ned,south,40\n")
    var sales = scan_csv("sales.csv")

    # rank inside over ranks each row within its region. "min" leaves a gap
    # after a tie, "dense" does not, and "ordinal" numbers the rows without
    # ties, in the order of over's order_by, here by rep, to make its numbers
    # fixed.
    var ranked = sales.with_columns(
        col("amount").rank("min", descending=True).over("region").alias("rnk"),
        col("amount").rank("dense", descending=True).over("region").alias("dense"),
        col("amount").rank("ordinal", descending=True).over("region", order_by=["rep"]).alias("rn"),
    )
    print(ranked.sort("region", "rn").select("region", "rep", "amount", "rnk", "dense", "rn").collect())

    # Without over, one ranking over every row.
    print(sales.with_columns(col("amount").rank("min", descending=True).alias("overall")).sort("overall", "rep").collect())

    # Keep the best of each region: the rows whose amount is their region's
    # largest, the rows a descending "min" rank gives rank 1. Both north reps tie.
    var best = sales.filter(col("amount") == col("amount").max().over("region"))
    print(best.select("region", "rep", "amount").sort("region", "rep").collect())
