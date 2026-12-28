# The form komira does not have yet: komira writes the frame into a Postgres
# table (komira-ai/komira#2335; docs/design/database_table_write.md, the
# Postgres slice). It must fail with the line of probe_postgres.error.txt.
from pathlib import Path

import komira

Path("sales.csv").write_text("id,region,qty\n1,north,2\n2,south,5\n")

df = komira.read_csv("sales.csv")
df.to_sql("sales", "postgresql://app@localhost/app", index=False)
