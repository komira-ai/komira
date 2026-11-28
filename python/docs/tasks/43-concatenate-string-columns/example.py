from pathlib import Path

import komira

Path("people.csv").write_text(
    "id,first,middle,last\n"
    "1,Ana,Q,Diaz\n"
    "2,Bo,,Lee\n"
    "3,Cy,R,Ito\n"
)

with komira.Session() as s:
    s.register_csv("people", "people.csv")

    # concat joins the values as they are.
    full = s.sql("SELECT id, concat(first, ' ', last) AS name FROM people ORDER BY id")
    print(full.to_arrow().to_pylist())

    # concat_ws puts a separator between the values and skips a missing one.
    spaced = s.sql(
        "SELECT id, concat_ws(' ', first, middle, last) AS name FROM people ORDER BY id"
    )
    print(spaced.to_arrow().to_pylist())

    # || gives NULL if either side is NULL (as in DuckDB), unlike concat.
    piped = s.sql("SELECT id, first || ' ' || last AS name FROM people ORDER BY id")
    print(piped.to_arrow().to_pylist())

    # The empty middle on row 2 is NULL, so that whole row is None here.
    piped_mid = s.sql(
        "SELECT id, first || ' ' || middle || ' ' || last AS name FROM people ORDER BY id"
    )
    print(piped_mid.to_arrow().to_pylist())

# pandas-shaped: + joins string columns, and a missing value gives a missing result.
df = komira.read_csv("people.csv")
df["name"] = df["first"] + " " + df["last"]
df["with_middle"] = df["first"].str.cat(df["middle"], sep=" ")
print(df.sort_values("id").materialize().to_arrow().to_pylist())
