from komira import col, scan_csv


def main() raises:
    # Product 6 has no name: the empty field reads as NULL.
    with open("products.csv", "w") as f:
        f.write("id,name\n1,Red Widget\n2,blue widget\n3,Gadget (large)\n4,Widget Pro\n5,Gizmo\n6,\n")
    var products = scan_csv("products.csv")

    # str.contains(text, literal=True) keeps the rows whose name contains the
    # text. The match is case-sensitive, so "blue widget" is not one.
    print(products.filter(col("name").str.contains("Widget", literal=True)).sort("id").collect())

    # The text is matched as it is: ( and ) need no escaping.
    print(products.filter(col("name").str.contains("(large)", literal=True)).collect())

    # A match that ignores case: lower-case the column, then look for the
    # lower-case text.
    var lower = col("name").str.to_lowercase()
    print(products.filter(lower.str.contains("widget", literal=True)).select("id").sort("id").collect())

    # starts_with and ends_with take the text as it is too.
    print(products.filter(col("name").str.starts_with("Widget")).select("id").collect())
    print(products.filter(col("name").str.ends_with("widget")).select("id").collect())

    # ~ keeps the rows that do not contain the text. A NULL name contains
    # nothing and lacks nothing, so product 6 is in neither answer.
    print(products.filter(~col("name").str.contains("idget", literal=True)).sort("id").collect())

    # A regular expression is refused when the frame runs: only literal=True
    # is supported.
    try:
        print(products.filter(col("name").str.contains("W.dget")).collect())
    except e:
        print(e)
