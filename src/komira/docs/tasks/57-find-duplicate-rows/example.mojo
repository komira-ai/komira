import komira
from komira import col, scan_csv


def main() raises:
    with open("people.csv", "w") as f:
        f.write(
            "id,name,email\n1,Ana,ana@example.com\n2,Bo,bo@example.com\n3,Ana B,ana@example.com\n"
            "4,Cy,cy@example.com\n5,Bo,bo@example.com\n6,Bo,bo@example.com\n"
        )
    var people = scan_csv("people.csv")

    # Group by the columns that define a duplicate and keep the groups seen
    # twice or more.
    var by_email = people.group_by("email").agg(komira.len().alias("n"))
    print(by_email.filter(col("n") > 1).sort("email").collect())

    # The key is every column named: name and email together find only Bo.
    var by_both = people.group_by("name", "email").agg(komira.len().alias("n"))
    print(by_both.filter(col("n") > 1).sort("name", "email").collect())

    # A window count keeps every row of each duplicated group, whole.
    print(people.filter(komira.len().over("email") > 1).sort("id").collect())

    # Only the extra copies: number the rows of each group by id and keep the
    # later ones, so the first row of a group is not reported.
    var numbered = people.with_columns(col("id").rank("ordinal").over("name", "email", order_by=["id"]).alias("rn"))
    print(numbered.filter(col("rn") > 1).select("id", "name", "email").sort("id").collect())
