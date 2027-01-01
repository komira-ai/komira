from komira import col, scan_csv, scan_parquet


def main() raises:
    with open("trips.csv", "w") as f:
        f.write("city,fare\nParis,8.5\nLyon,12.0\nLyon,30.25\n")
    scan_csv("trips.csv").sink_parquet("trips.parquet")
    print(
        scan_parquet("trips.parquet")
        .filter(col("fare") > 5.0)
        .group_by("city")
        .agg(col("fare").sum().alias("total"), col("fare").count().alias("trips"))
        .sort("city")
        .collect()
    )
