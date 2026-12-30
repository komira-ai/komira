"""`db_postgres` — the Postgres driver for `db`.

`PgDatabase` conforms to the backend-generic `SqlDatabase` trait over the
`db_postgres.wire` client; `PgPool` is the `Pool[PgDatabase]` specialization.

Public surface:
  POOLED_CONNECT_NEEDS_REACTOR — what `PgDatabase.pooled_connect` raises
  PgDatabase         — the Postgres `SqlDatabase` conformer
  pg_rows_to_db_rows — PgRow set -> DbRows
  to_pg_params       — DbValue list -> Postgres bind parameters
  PgPool             — the pooled Postgres connections

Encapsulation: no UnsafePointer crosses any public boundary; no wildcard
origins; no unsafe_from_address.
"""

from db_postgres.pg_driver import (
    POOLED_CONNECT_NEEDS_REACTOR,
    PgDatabase,
    pg_rows_to_db_rows,
    to_pg_params,
)
from db_postgres.pg_pool import PgPool
