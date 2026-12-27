# The form komira does not have yet: komira writes the records into a Postgres
# table (komira-ai/komira#2335; docs/design/database_table_write.md, the
# Postgres slice). It must fail with the line of probe_postgres.error.txt.
import json
from pathlib import Path

import komira

Path("events.jsonl").write_text(json.dumps({"id": 1, "name": "ana"}) + "\n")

df = komira.read_json("events.jsonl", lines=True)
df.to_sql("events", "postgresql://app@localhost/app", index=False)
