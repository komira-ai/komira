import komira
from komira import col, scan_csv, when


def main() raises:
    # Sales whose category is spelled several ways, and a table of known
    # misspellings and what each should become.
    with open("sales.csv", "w") as f:
        f.write("id,category,amount\n1,Books,10\n2,  books,20\n3,BOOKS ,5\n4,Toys,7\n5,toys,8\n6,Tys,3\n7,Games,4\n8,games,6\n")
    with open("fixes.csv", "w") as f:
        f.write("raw,clean\ntys,toys\n")
    var sales = scan_csv("sales.csv")

    # The spellings as they are, each between brackets to show its spaces:
    # eight values for three categories.
    var spellings = sales.group_by("category").agg(komira.len().alias("n"))
    print(spellings.select(("[" + col("category") + "]").alias("category"), col("n")).sort("category").collect())

    # Trim and lower-case, then map the known misspellings through the lookup
    # table: a left join keeps every sale, and fill_null keeps the cleaned
    # value where the table has no fix for it.
    var cleaned = sales.with_columns(col("category").str.strip_chars().str.to_lowercase())
    var fixed = cleaned.join(scan_csv("fixes.csv"), left_on="category", right_on="raw", how="left").with_columns(
        col("clean").fill_null(col("category")).alias("category")
    )
    print(fixed.group_by("category").agg(col("amount").sum().alias("total")).sort("category").collect())

    # For a few fixes, when/then does it without a table.
    var by_case = cleaned.with_columns(
        when(col("category") == "tys").then("toys").otherwise(col("category")).alias("category")
    )
    print(by_case.group_by("category").agg(komira.len().alias("n")).sort("category").collect())
