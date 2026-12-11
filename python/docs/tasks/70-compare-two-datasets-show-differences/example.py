from pathlib import Path

import komira

# Two versions of a small stock table, keyed by id.
Path("stock_old.csv").write_text("id,qty\n1,10\n2,5\n3,7\n")
Path("stock_new.csv").write_text("id,qty\n2,5\n3,9\n4,3\n")

old = komira.read_csv("stock_old.csv")
new = komira.read_csv("stock_new.csv")

# pandas-shaped: an outer merge on the key lines the versions up. A row with no
# partner was removed or added; a row with two different values changed.
both = old.merge(new, on="id", how="outer", suffixes=("_old", "_new"))
diff = both[both["qty_old"].isna() | both["qty_new"].isna() | (both["qty_old"] != both["qty_new"])]
diff = diff.assign(kind="changed")
diff = diff.assign(kind=diff["kind"].mask(diff["qty_new"].isna(), "removed").mask(diff["qty_old"].isna(), "added"))
diff = diff.rename(columns={"id": "key_id", "qty_old": "old_qty", "qty_new": "new_qty"})
for row in diff[["key_id", "kind", "old_qty", "new_qty"]].sort_values("key_id").materialize().to_arrow().to_pylist():
    print(row)

# The same three questions, one frame each.
removed = old[~old["id"].isin(new["id"])]
added = new[~new["id"].isin(old["id"])]
matched = old.merge(new, on="id", suffixes=("_old", "_new"))
changed = matched[matched["qty_old"] != matched["qty_new"]]
for frame in (removed, added, changed):
    print(frame.sort_values("id").materialize().to_arrow().to_pylist())
