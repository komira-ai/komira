from pathlib import Path

import komira
import komira.pl as kpl

# Cy has no score: the empty field reads as NULL.
Path("scores.csv").write_text(
    "name,team,score\n"
    "Ana,red,9\n"
    "Bo,blue,7\n"
    "Cy,red,\n"
    "Di,blue,9\n"
    "Ed,red,7\n"
    "Flo,blue,5\n"
)


def names(result):
    return result.to_arrow()["name"].to_pylist()


# pandas-shaped: one direction per key, and NULLs last unless na_position="first".
df = komira.read_csv("scores.csv")
# A result is read once: keep its Arrow table to read it twice.
by_team = df.sort_values(["team", "score"], ascending=[True, False]).materialize().to_arrow()
for row in by_team.to_pylist():
    print(row)
print(names(df.sort_values(["score", "name"], ascending=[False, True], na_position="first").materialize()))
print(by_team["name"].to_pylist())

# polars-shaped: nulls come first unless nulls_last=True.
lf = kpl.scan_csv("scores.csv")
print(names(lf.sort(["score", "name"], descending=[True, False]).collect()))
print(names(lf.sort(["team", "score"], descending=[False, True]).collect()))
print(names(lf.sort(["team", "score"], descending=[False, True], nulls_last=True).collect()))
