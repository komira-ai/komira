from komira import col, scan_csv


def main() raises:
    # Sales per rep, in three regions.
    with open("sales.csv", "w") as f:
        f.write(
            "region,rep,amount\neast,Ana,120\neast,Bo,80\neast,Cy,200\neast,Di,150\n"
            "west,Ed,90\nwest,Flo,60\nwest,Gus,300\nnorth,Hal,50\n"
        )
    var sales = scan_csv("sales.csv")

    # Number the rows of each region, largest amount first, then keep the
    # numbers up to 2. rank("ordinal") numbers tied amounts in the order of
    # over's order_by, here by rep, so the numbers are fixed.
    var numbered = sales.with_columns(
        col("amount").rank("ordinal", descending=True).over("region", order_by=["rep"]).alias("rn")
    )
    print(numbered.filter(col("rn") <= 2).sort("region", "rn").select("region", "rep", "amount").collect())

    # The top row of each region needs no number: keep the rows whose amount is
    # their region's largest. A max inside over can sit in filter itself.
    var best = sales.filter(col("amount") == col("amount").max().over("region"))
    print(best.sort("region").collect())
