"""komira: SQL over your files, through the komira engine's shared library.

    from komira import Session, files

    def main() raises:
        var session = Session()
        session.add_sql_binding("trips", files("trips.parquet"))
        print(session.sql("SELECT city, count(*) AS trips FROM trips GROUP BY city ORDER BY city"))

`Session` is one engine, `files` a source of Parquet files, and `Result` the
answer of a query. Every call raises komira_error's `KomiraError`. The engine
is libkomira, opened from the loader's search path; this package compiles no
engine code.
"""

from .files import Files, files
from .result import Result
from .session import Session
