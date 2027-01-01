from komira import col, scan_csv


def main() raises:
    # Names with spaces at their ends, mixed case and a hyphen. The quotes keep
    # the spaces at the ends of a field.
    with open("people.csv", "w") as f:
        f.write('id,name\n1,"  Ana SMITH "\n2,bo-JONES\n3," cy   LEE"\n')
    var people = scan_csv("people.csv")

    # The functions compose: strip_chars takes the spaces off both ends, and
    # to_lowercase the case of what is left.
    print(people.select(col("id"), col("name").str.strip_chars().str.to_lowercase()).sort("id").collect())

    # strip_chars leaves the spaces inside a value: the lengths before and after.
    print(
        people.select(
            col("id"),
            col("name").str.len_chars().alias("before"),
            col("name").str.strip_chars().str.len_chars().alias("after"),
        )
        .sort("id")
        .collect()
    )
