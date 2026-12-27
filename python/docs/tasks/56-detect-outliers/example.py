from pathlib import Path

import komira
from komira import pl

# Ten order totals; two of them are far from the rest.
totals = [10, 12, 11, 13, 12, 11, 10, 95, 12, -40]
Path("orders.csv").write_text(
    "id,total\n" + "".join(f"{i},{t}\n" for i, t in enumerate(totals, 1))
)

# A z-score rule: flag a value more than 1.5 standard deviations from the mean.
# The standard deviation is the population one, Series.std(ddof=0), a float at
# once; the mean is the polars-shaped pl.col("total").mean() over the whole column.
df = komira.read_csv("orders.csv")
sd = df["total"].std(ddof=0)
z = (pl.col("total") - pl.col("total").mean()) / sd
flagged = (
    pl.scan_csv("orders.csv")
    .with_columns(z=z)
    .filter(pl.col("z").abs() > 1.5)
    .sort("id")
)
for row in flagged.collect().to_arrow().to_pylist():
    print(f"id={row['id']} total={row['total']} z={row['z']:.2f}")

# The interquartile-range rule: flag a value below Q1 - 1.5 * IQR or above
# Q3 + 1.5 * IQR. Series.quantile runs at once and gives a float.
q1, q3 = df["total"].quantile(0.25), df["total"].quantile(0.75)
iqr = q3 - q1
low, high = q1 - 1.5 * iqr, q3 + 1.5 * iqr
print(f"q1={q1} q3={q3} iqr={iqr} fences=({low}, {high})")
outliers = df[(df["total"] < low) | (df["total"] > high)].sort_values("id")
for row in outliers.materialize().to_arrow().to_pylist():
    print(f"id={row['id']} total={row['total']}")
