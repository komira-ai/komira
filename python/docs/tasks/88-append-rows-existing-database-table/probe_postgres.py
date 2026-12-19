# The form komira does not have yet: komira appends the frame's rows to an
# existing Postgres table (komira-ai/komira#2335;
# docs/design/database_table_write.md, the Postgres slice). It must fail with
# the line of probe_postgres.error.txt.
from pathlib import Path

import komira

Path("new_events.csv").write_text("id,name,ms\n3,cy,75\n4,di,30\n")

df = komira.read_csv("new_events.csv")
df.to_sql("events", "postgresql://app@localhost/app", if_exists="append", index=False)
