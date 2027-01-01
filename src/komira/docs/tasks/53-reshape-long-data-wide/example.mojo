from komira import col, scan_csv, when


def main() raises:
    # One row per name and quarter. Bo has no q2 and Cy no q3, and Cy has two
    # q2 rows.
    with open("scores.csv", "w") as f:
        f.write("name,quarter,score\nAna,q1,10\nAna,q2,20\nAna,q3,30\nBo,q1,5\nBo,q3,7\nCy,q1,1\nCy,q2,2\nCy,q2,4\n")
    var scores = scan_csv("scores.csv")

    # One row per name and one column per listed quarter: each column is the
    # max of the scores of its quarter. otherwise(None) leaves the other
    # quarters' scores NULL, so a name with no row for a quarter gets NULL,
    # and max keeps the larger of Cy's two q2 scores.
    var wide = scores.group_by("name").agg(
        when(col("quarter") == "q1").then(col("score")).otherwise(None).max().alias("q1"),
        when(col("quarter") == "q2").then(col("score")).otherwise(None).max().alias("q2"),
        when(col("quarter") == "q3").then(col("score")).otherwise(None).max().alias("q3"),
    )
    print(wide.sort("name").collect())

    # sum adds Cy's two q2 scores. A sum of no values is 0, as in polars, so a
    # pair that never occurs, and q4, listed but in no row, sum to 0.
    var sums = scores.group_by("name").agg(
        when(col("quarter") == "q1").then(col("score")).otherwise(None).sum().alias("q1"),
        when(col("quarter") == "q2").then(col("score")).otherwise(None).sum().alias("q2"),
        when(col("quarter") == "q3").then(col("score")).otherwise(None).sum().alias("q3"),
        when(col("quarter") == "q4").then(col("score")).otherwise(None).sum().alias("q4"),
    )
    print(sums.sort("name").collect())
