from pathlib import Path

import komira
from komira import pl

Path("contacts.csv").write_text(
    "name,city,phone,score\n"
    "Ana,Oslo,555-0101,8\n"
    "Bo,N/A,n/a,-1\n"
    "Cy,Lima,555-0103,6\n"
    "Di,N/A,-,-1\n"
)

# polars-shaped: when(value is a placeholder) then None, otherwise keep it.
# is_in takes a list of spellings, so several placeholders are one condition.
placeholders = ["N/A", "n/a", "-"]
clean = (
    pl.scan_csv("contacts.csv")
    .with_columns(
        *[
            pl.when(pl.col(c).is_in(placeholders)).then(None).otherwise(pl.col(c)).alias(c)
            for c in ["city", "phone"]
        ]
    )
    .sort("name")
    .collect()
)
print(clean.to_arrow().to_pylist())

# pandas-shaped: replace(list, None) turns every listed spelling into null in
# each column whose type can hold it, and a dict names a column's own values.
df = komira.read_csv("contacts.csv")
clean = df.replace(["N/A", "n/a", "-"], None).replace({"score": -1}, None)
print(clean.sort_values("name").materialize().to_arrow().to_pylist())
print(clean[["score"]].mean().materialize().to_arrow().to_pylist())
# s.replace does one column.
city = df.assign(city=df["city"].replace("N/A", None))[["name", "city"]]
print(city.sort_values("name").materialize().to_arrow().to_pylist())

# SQL: NULLIF(value, sentinel) is NULL where the value equals the sentinel.
# It takes a numeric column; a text column goes through the frame above.
with komira.Session() as s:
    s.register_csv("contacts", "contacts.csv")
    scores = s.sql("SELECT name, NULLIF(score, -1) AS score FROM contacts ORDER BY name")
    sql_scores = scores.to_arrow().to_pylist()
    print(sql_scores)
    mean = s.sql("SELECT avg(NULLIF(score, -1)) AS mean FROM contacts").to_arrow().to_pylist()
    print(mean)

# pandas-shaped: Series.mask(cond) is missing where cond holds, and the mean
# skips it; Series.where(cond) keeps the value where cond holds and puts None
# elsewhere, so where(score != -1) is the same column.
score = df["score"]
masked = df.assign(score=score.mask(score == -1))[["name", "score"]]
assert masked.sort_values("name").materialize().to_arrow().to_pylist() == sql_scores
kept = df.assign(score=score.where(score != -1))[["name", "score"]]
assert kept.sort_values("name").materialize().to_arrow().to_pylist() == sql_scores
masked_mean = df.assign(score=score.mask(score == -1)).agg(mean=("score", "mean"))
assert masked_mean.materialize().to_arrow().to_pylist() == mean
