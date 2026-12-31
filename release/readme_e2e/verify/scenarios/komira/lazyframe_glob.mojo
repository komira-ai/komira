from komira import col, scan_csv, scan_parquet


def main() raises:
    with open("trips_0.csv", "w") as f:
        f.write("city,fare\nParis,8.5\nLyon,12.0\n")
    with open("trips_1.csv", "w") as f:
        f.write("city,fare\nLyon,30.25\nNice,9.75\nNice,4.0\n")
    scan_csv("trips_0.csv").sink_parquet("trips_0.parquet")
    scan_csv("trips_1.csv").sink_parquet("trips_1.parquet")
    print(
        scan_parquet("trips_*.parquet")
        .filter(col("fare") > 5.0)
        .group_by("city")
        .agg(col("fare").sum().alias("total"), col("fare").count().alias("trips"))
        .sort("city")
        .collect()
    )
