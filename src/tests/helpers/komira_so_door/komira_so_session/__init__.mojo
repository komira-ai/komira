# komira_so_session: a test's session on the published libkomira with its
# tables, SQL and credentials. `SoSession` (so_session.mojo) is a `SoDoor` and
# the rest of libkomira's calls on the same context;
# komira_plan_harness/door_ffi.mojo makes them. A test over it compiles none of the engine.
#
#     var s = SoSession.open()
#     s.register_csv("t", "t.csv")
#     var rows = s.sql("select count(*) as n from t")
#     var refused = s.sql_refusal("select * from missing")   # SoRefusal
#     var id = s.credential_add(KOMIRA_CRED_AWS_KEYS, "lake")
#     s.add_sql_binding("trips", source_bytes)
from .so_session import COMMA, KOMIRA_BIND_SESSION, SoSession
