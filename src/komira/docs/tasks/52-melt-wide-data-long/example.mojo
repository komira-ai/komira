from komira import col, concat, lit, scan_csv


def main() raises:
    # One row per name and one column per quarter. Bo has no q2 score: an
    # empty cell, which scan_csv reads as NULL.
    with open("scores.csv", "w") as f:
        f.write("name,q1,q2,q3\nAna,10,20,30\nBo,5,,7\nCy,1,2,3\n")
    var scores = scan_csv("scores.csv")

    # One frame per quarter column, stacked with concat: the name, the
    # column's name as a literal in quarter, and its value as score.
    var long = concat(
        [
            scores.select(col("name"), lit("q1").alias("quarter"), col("q1").alias("score")),
            scores.select(col("name"), lit("q2").alias("quarter"), col("q2").alias("score")),
            scores.select(col("name"), lit("q3").alias("quarter"), col("q3").alias("score")),
        ]
    )

    # Without the missing scores: drop the rows whose score is NULL.
    print(long.drop_nulls("score").sort("name", "quarter").collect())

    # Every name and column, Bo's missing q2 kept as a row with a NULL score.
    print(long.sort("name", "quarter").collect())

    # A row's label is any text, and a column not stacked (q3) stays a column,
    # repeated on each of its name's rows.
    var labelled = concat(
        [
            scores.select(col("name"), col("q3"), lit("first").alias("quarter"), col("q1").alias("score")),
            scores.select(col("name"), col("q3"), lit("second").alias("quarter"), col("q2").alias("score")),
        ]
    )
    print(labelled.drop_nulls("score").sort("name", "quarter").collect())
