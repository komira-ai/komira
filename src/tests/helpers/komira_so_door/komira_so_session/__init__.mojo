# komira_so_session: a test's session on the published libkomira with its
# bindings and credentials. `SoSession` (so_session.mojo) is a `SoDoor` and
# the rest of libkomira's calls on the same context;
# komira_plan_harness/door_ffi.mojo makes them. A test over it compiles none of the engine.
#
#     var s = SoSession.open()
#     var binding = s.csv_binding("t.csv")
#     var id = s.credential_add(KOMIRA_CRED_AWS_KEYS, "lake")
#     s.credential_seal(id)
#     s.bind_source("trips", source_bytes)
#     var rows = s.door.run(plan_bytes)                      # a Table
#     var refused = s.bind_source_refusal("", source_bytes)  # SoRefusal
from .so_session import COMMA, KOMIRA_BIND_SESSION, SoSession
