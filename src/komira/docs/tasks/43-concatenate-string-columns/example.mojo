from komira import col, scan_csv


def main() raises:
    # Bo has no middle initial: the empty field is read as NULL.
    with open("people.csv", "w") as f:
        f.write("id,first,middle,last\n1,Ana,Q,Diaz\n2,Bo,,Lee\n3,Cy,R,Ito\n")
    var people = scan_csv("people.csv")

    # + joins two strings, or a string and a literal. A number is made a string
    # first with cast.
    print(
        people.select(
            col("id"),
            (col("first") + " " + col("last")).alias("name"),
            (col("id").cast("string") + ": " + col("last")).alias("label"),
        )
        .sort("id")
        .collect()
    )

    # + gives NULL when either side is NULL: Bo has no middle initial, so his
    # whole name is NULL.
    print(
        people.select(col("id"), (col("first") + " " + col("middle") + " " + col("last")).alias("name"))
        .sort("id")
        .collect()
    )

    # Skip a missing part with its separator: " " + middle is NULL where middle
    # is, and fill_null("") makes that part empty.
    print(
        people.select(col("id"), (col("first") + (" " + col("middle")).fill_null("") + " " + col("last")).alias("name"))
        .sort("id")
        .collect()
    )
