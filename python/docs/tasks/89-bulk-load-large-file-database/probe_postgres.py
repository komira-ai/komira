# The form komira does not have yet: komira loads the file into a Postgres
# table (komira-ai/komira#2335; docs/design/database_table_write.md, the
# Postgres slice). It must fail with the line of probe_postgres.error.txt.
from pathlib import Path

import komira

Path("sales.csv").write_text("id,region,cents\n1,north,120\n2,south,340\n")

df = komira.read_csv("sales.csv")
df[df["cents"] > 0].to_sql("sales", "postgresql://app@localhost/app", if_exists="append", index=False)
