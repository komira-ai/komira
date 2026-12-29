from pathlib import Path

import komira

Path("days.csv").write_text(
    "id,d\n"
    "1,2026-10-01\n"
    "2,2026-10-03\n"
    "3,2026-11-15\n"
    "4,2026-12-25\n"
)

# pandas-shaped: the .dt accessor of a date column. Monday is 0, as in pandas;
# add 1 for the ISO numbering, Monday 1 to Sunday 7.
df = komira.read_csv("days.csv")
iso = df.assign(
    yr=df["d"].dt.year,
    mon=df["d"].dt.month,
    dow=df["d"].dt.weekday + 1,
).sort_values("id")[["d", "yr", "mon", "dow"]]
print(iso.materialize().to_arrow().to_pylist())

parts = df.assign(
    year=df["d"].dt.year,
    month=df["d"].dt.month,
    weekday=df["d"].dt.weekday,
    day_name=df["d"].dt.day_name(),
    month_name=df["d"].dt.month_name(),
).sort_values("id")[["d", "year", "month", "weekday", "day_name", "month_name"]]
print(parts.materialize().to_arrow().to_pylist())

# The parts are ordinary columns: here, the rows that fall on a weekend.
weekend = df[df["d"].dt.weekday >= 5][["id"]]
print(weekend.sort_values("id").materialize().to_arrow().to_pylist())
