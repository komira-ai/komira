from komira import col, scan_csv


def main() raises:
    # A small CSV file: an empty field reads as NULL.
    with open("people.csv", "w") as f:
        f.write("id,name,score,city\n1,Ana,9.5,Oslo\n2,Bo,,Lima\n3,,7.0,\n4,,,Rome\n5,,,\n")
    var people = scan_csv("people.csv")

    # Keep the rows with no missing value: drop_nulls() tests every column.
    print(people.drop_nulls().sort("id").collect())

    # Test one column only: the rows whose score is present.
    print(people.drop_nulls("score").sort("id").collect())

    # Test some columns: the rows with both a name and a city.
    print(people.drop_nulls(["name", "city"]).select("id").sort("id").collect())

    # | keeps a row that has a value in at least one of the columns.
    print(people.filter(col("name").is_not_null() | col("score").is_not_null()).select("id").sort("id").collect())
