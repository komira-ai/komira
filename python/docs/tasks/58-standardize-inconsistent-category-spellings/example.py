from pathlib import Path

import komira
import komira.pl as pl

Path("sales.csv").write_text(
    "id,category,amount\n"
    "1,Books,10\n"
    "2,  books,20\n"
    "3,BOOKS ,5\n"
    "4,Toys,7\n"
    "5,toys,8\n"
    "6,Tys,3\n"
    "7,Games,4\n"
    "8,games,6\n"
)
# A table of known misspellings and what each should become.
Path("fixes.csv").write_text("raw,clean\ntys,toys\n")

# polars-shaped: trim and lower-case, then map the known misspellings through a
# lookup table with a left join; a value the table does not name keeps its cleaned spelling.
cleaned = pl.scan_csv("sales.csv").with_columns(pl.col("category").str.strip_chars().str.to_lowercase())
fixes = pl.scan_csv("fixes.csv")
fixed = cleaned.join(fixes, left_on="category", right_on="raw", how="left").with_columns(
    pl.col("clean").fill_null(pl.col("category")).alias("category")
)
print(fixed.group_by("category").agg(pl.col("amount").sum().alias("total")).sort("category").collect().to_arrow().to_pylist())

# For a few fixes, when/then does it without a table.
by_case = cleaned.with_columns(
    pl.when(pl.col("category") == "tys").then(pl.lit("toys")).otherwise(pl.col("category")).alias("category")
)
print(by_case.group_by("category").agg(pl.len().alias("rows")).sort("category").collect().to_arrow().to_pylist())

# pandas-shaped: .str.strip() removes the whitespace, .str.lower() fixes the case.
df = komira.read_csv("sales.csv")
df["category"] = df["category"].str.strip().str.lower()
totals = df.groupby("category", as_index=False)["amount"].sum().sort_values("category")
print(totals.materialize().to_arrow().to_pylist())
