import komira
from komira import col, scan_csv


def main() raises:
    # West pear has no price, and north apple has no sales.
    with open("sales.csv", "w") as f:
        f.write("region,product,units\neast,apple,10\neast,pear,5\nwest,apple,7\nwest,pear,3\n")
    with open("prices.csv", "w") as f:
        f.write("region,product,price\neast,apple,2\neast,pear,4\nwest,apple,3\nnorth,apple,9\n")
    var sales = scan_csv("sales.csv")
    var prices = scan_csv("prices.csv")

    # on= takes a list of keys: a row matches where every key is equal. The
    # inner join drops west pear and north apple, which have no partner, and
    # keeps one copy of each key.
    var keys: List[String] = ["region", "product"]
    print(sales.join(prices, keys).sort("region", "product").collect())

    # Keys named differently on the two sides go in left_on and right_on,
    # pair by pair. how="left" keeps every sale: west pear's price is NULL.
    var renamed = prices.select(col("region").alias("area"), col("product").alias("item"), col("price"))
    var left_on: List[String] = ["region", "product"]
    var right_on: List[String] = ["area", "item"]
    var priced = sales.join(renamed, how="left", left_on=left_on^, right_on=right_on^)
    print(priced.sort("region", "product").collect())

    # On product alone, each sale matches the price of every region that
    # sells it: 2 apple sales times 3 apple prices, plus 2 pear sales times
    # 1, is 8.
    print(sales.join(prices, on="product").select(komira.len().alias("n")).collect())
