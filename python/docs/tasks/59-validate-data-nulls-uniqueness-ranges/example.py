from pathlib import Path

import komira

Path("people.csv").write_text(
    "id,name,age\n1,Ana,34\n2,Bo,\n3,Cy,29\n3,Di,150\n5,,41\n6,Ed,-2\n"
)

df = komira.read_csv("people.csv")
per_id = df.groupby("id").size()

# One frame per rule, with a bool column `bad` that is true for each row breaking it;
# summing the column counts them.
checks = {
    "name is null": df.assign(bad=df["name"].isna()),
    "age is null": df.assign(bad=df["age"].isna()),
    "age outside 0..120": df.assign(bad=(df["age"] < 0) | (df["age"] > 120)),
    "id repeated": per_id.assign(bad=per_id["size"] > 1),
}

for rule, frame in checks.items():
    bad = frame[["bad"]].sum().materialize().to_arrow().to_pylist()[0]["bad"]
    print(f"{'FAIL' if bad else 'ok  '} {rule}: {bad}")

# The offending rows, not just their count.
offending = df[
    df["name"].isna() | df["age"].isna() | (df["age"] < 0) | (df["age"] > 120)
].sort_values(["id", "name"])
for row in offending.materialize().to_arrow().to_pylist():
    print(row)
