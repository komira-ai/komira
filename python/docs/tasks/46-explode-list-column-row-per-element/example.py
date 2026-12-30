from pathlib import Path

import komira

Path("posts.csv").write_text("id,tags\n1,red;blue\n2,green\n3,blue;green;yellow\n")

# pandas-shaped: str.split makes the list column, and explode replaces it by
# its elements, the other columns repeated on every element's row.
df = komira.read_csv("posts.csv")
df = df.assign(tags=df["tags"].str.split(";")).explode("tags")
print(df.sort_values(["id", "tags"]).materialize().to_arrow().to_pylist())
