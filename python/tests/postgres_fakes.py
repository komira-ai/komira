"""A loopback stand-in of a Postgres server, for tests that read a table or a
query with `komira.read_sql*` through libkomira.

`FakePostgres(password, tables, queries)` listens on 127.0.0.1, on a port the
kernel picks (port 0), and serves each connection on a thread of its own. It
speaks what a COPY reader sends:

- `SSLRequest`: answered `S` and a TLS handshake with the server certificate
  and key given (a test passes http_core's committed leaf pair), or `N` when
  `tls=False`;
- the startup message, then SCRAM-SHA-256: the client's proof is checked
  against `password` (the salted password, the client key, the stored key and
  the auth message, as RFC 5802 gives them); a wrong proof is answered with a
  FATAL `ErrorResponse` of SQLSTATE 28P01 whose text holds the user and the
  password it was given, so that a test sees a client that copies a server's
  text into its message;
- `Parse` / `Describe` of the unnamed statement / `Sync`: the columns of a
  table (`SELECT * FROM "<schema>"."<table>"`) or of a query text given in
  `queries`; any other text is SQLSTATE 42P01;
- simple queries: `BEGIN ...`, `COMMIT`, `ROLLBACK`, and `COPY (<select>) TO
  STDOUT (FORMAT binary)` of the same two shapes, answered with the binary
  COPY stream of the rows (a table's select names its quoted columns, in the
  order asked, and may end `LIMIT <n>`);
- the parallel read (docs/design/database_source.md, "Parallel reads"), each
  answered as Postgres answers it: the `relkind, relpages` row of a table in
  `pg_class` (`pages={"schema.table": (relkind, relpages)}`, `('r', 0)` for a
  table not in it) as one text row; `SELECT pg_export_snapshot()` as one text
  row, a fixed id recorded in `FakePostgres.exported` (not recorded while a test
  sets `forget_exports`, so that a worker's `SET` is refused); `SET TRANSACTION
  SNAPSHOT '<id>'`, `SET` for an exported id and SQLSTATE 22023 for any other;
  a table's COPY with a `WHERE ctid ...` range of whole pages (row i of a
  table of P pages lies on page floor(i * P / rows)); a query's
  `SELECT MIN("c"), MAX("c") FROM (<query>\n) AS p`, as a simple query (text
  row, NULLs when there are no rows) and as a `Parse` / `Describe` (two int8
  columns); and a query's `COPY (SELECT * FROM (<query>\n) AS p WHERE <range
  of "c">) TO STDOUT (FORMAT binary)`, the range being `< cut OR IS NULL`,
  `>= cut AND < cut` or `>= cut`;
- `Terminate`.

A table is `{"schema.table": (columns, rows)}` and a query text maps to the
same pair, `columns` being `[(name, type)]` for the types `int8`, `int4`,
`text`, `float8` and `bool`, and `rows` tuples of Python values (None is
NULL). Every SQL text a connection sent is in `FakePostgres.sql`, in order,
the SQL of each connection, in the order its startup came, in
`FakePostgres.connections` (a list of lists), every text with the number of
its connection (its index in `connections`) in one order in
`FakePostgres.ordered`, and the user and database of
every startup in `FakePostgres.startups`. A
connection the fake cannot answer is closed and its reason is in
`FakePostgres.errors`. `FakePostgres.refused_tls` and `auth_failures` count
the TLS requests and the logins it refused. Each record is made before the
reply (or the close) the client sees, so a test may read it as soon as its call
returns.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import os
import re
import socketserver
import ssl
import struct
import threading

SSL_REQUEST = 80877103
PROTOCOL_3 = 196608
ITERATIONS = 4096

# type name -> (oid, length, encoder of a value into its binary COPY form)
_TYPES = {
    "int8": (20, 8, lambda v: struct.pack(">q", v)),
    "int4": (23, 4, lambda v: struct.pack(">i", v)),
    "text": (25, -1, lambda v: v.encode("utf-8")),
    "float8": (701, 8, lambda v: struct.pack(">d", v)),
    "bool": (16, 1, lambda v: b"\x01" if v else b"\x00"),
}

_TABLE_SELECT = re.compile(r'SELECT \* FROM "((?:[^"]|"")*)"\."((?:[^"]|"")*)"')
_COPY_TABLE = re.compile(
    r'COPY \(SELECT ((?:"(?:[^"]|"")*"(?:, )?)+) FROM "((?:[^"]|"")*)"\."((?:[^"]|"")*)"'
    r"(?: WHERE (ctid .*?))?(?: LIMIT (\d+))?\) TO STDOUT \(FORMAT binary\)"
)
_CTID_RANGES = (
    re.compile(r"ctid < '\((\d+),0\)'"),
    re.compile(r"ctid >= '\((\d+),0\)' AND ctid < '\((\d+),0\)'"),
    re.compile(r"ctid >= '\((\d+),0\)'"),
)
_PAGES = re.compile(r"SELECT relkind, relpages FROM pg_catalog\.pg_class WHERE oid = E'(.*)'::pg_catalog\.regclass", re.DOTALL)
_BOUNDS = re.compile(r'SELECT MIN\("((?:[^"]|"")*)"\), MAX\("((?:[^"]|"")*)"\) FROM \((.*)\n\) AS p', re.DOTALL)
_COPY_PARTITION = re.compile(
    r'COPY \(SELECT \* FROM \((.*)\n\) AS p WHERE "((?:[^"]|"")*)" (.*)\) TO STDOUT \(FORMAT binary\)', re.DOTALL
)
_EXPORTED = "00000003-0000001B-1"
_SET_SNAPSHOT = re.compile(r"SET TRANSACTION SNAPSHOT '([^']*)'")
_COPY_QUERY = re.compile(r"COPY \((.*?)\n?\) TO STDOUT \(FORMAT binary\)", re.DOTALL)


def _message(kind: bytes, body: bytes = b"") -> bytes:
    return kind + struct.pack(">i", len(body) + 4) + body


def _error(sqlstate: str, text: str, severity: str = "FATAL") -> bytes:
    fields = f"S{severity}\0V{severity}\0C".encode() + sqlstate.encode() + b"\0M" + text.encode() + b"\0\0"
    return _message(b"E", fields)


def _auth(code: int, body: bytes = b"") -> bytes:
    return _message(b"R", struct.pack(">i", code) + body)


def _hmac(key: bytes, data: bytes) -> bytes:
    return hmac.new(key, data, hashlib.sha256).digest()


def _plain(name: str) -> str:
    """An identifier as it was written inside double quotes."""
    return name.replace('""', '"')


def _unquote(name: str) -> str:
    return _plain(name[1:-1])


class _Done(Exception):
    """The client is finished with the connection."""


class _Handler(socketserver.BaseRequestHandler):
    server: _Server

    def handle(self) -> None:
        fake = self.server.fake
        sock = self.request
        try:
            self.sock = sock
            if not self._ssl_and_startup(fake):
                return
            self._serve(fake)
        except (_Done, OSError):  # the client hung up, as a refused login does
            pass
        except Exception as e:  # recorded; the connection is closed
            with fake._lock:
                fake.errors.append(f"{type(e).__name__}: {e}")
        finally:
            try:
                self.sock.close()
            except OSError:
                pass

    # -- reading --------------------------------------------------------------

    def _read(self, n: int) -> bytes:
        out = b""
        while len(out) < n:
            chunk = self.sock.recv(n - len(out))
            if not chunk:
                raise _Done()
            out += chunk
        return out

    def _typed(self) -> tuple[bytes, bytes]:
        kind = self._read(1)
        (size,) = struct.unpack(">i", self._read(4))
        return kind, self._read(size - 4)

    # -- startup --------------------------------------------------------------

    def _ssl_and_startup(self, fake: FakePostgres) -> bool:
        (size,) = struct.unpack(">i", self._read(4))
        (code,) = struct.unpack(">i", self._read(4))
        rest = self._read(size - 8)
        if code == SSL_REQUEST:
            if fake._context is None:
                with fake._lock:
                    fake.refused_tls += 1
                self.sock.sendall(b"N")
                return False
            self.sock.sendall(b"S")
            self.sock = fake._context.wrap_socket(self.sock, server_side=True)
            (size,) = struct.unpack(">i", self._read(4))
            (code,) = struct.unpack(">i", self._read(4))
            rest = self._read(size - 8)
        if code != PROTOCOL_3:
            raise ValueError(f"startup code {code}")
        parts = rest.split(b"\0")
        options = dict(zip(parts[0::2], parts[1::2]))
        user = options.get(b"user", b"").decode()
        with fake._lock:
            fake.startups.append((user, options.get(b"database", b"").decode()))
            self.log: list[str] = []
            fake.connections.append(self.log)
            self.number = len(fake.connections) - 1
        return self._scram(fake, user)

    def _scram(self, fake: FakePostgres, user: str) -> bool:
        self.sock.sendall(_auth(10, b"SCRAM-SHA-256\0\0"))
        kind, body = self._typed()
        assert kind == b"p", kind
        mechanism, _, rest = body.partition(b"\0")
        assert mechanism == b"SCRAM-SHA-256", mechanism
        (size,) = struct.unpack(">i", rest[:4])
        first = rest[4 : 4 + size].decode()
        assert first.startswith("n,,"), first
        bare = first[3:]
        fields = dict(part.split("=", 1) for part in bare.split(","))
        nonce = fields["r"] + base64.b64encode(os.urandom(12)).decode()
        salt = os.urandom(16)
        server_first = f"r={nonce},s={base64.b64encode(salt).decode()},i={ITERATIONS}"
        self.sock.sendall(_auth(11, server_first.encode()))
        kind, body = self._typed()
        assert kind == b"p", kind
        final = body.decode()
        without_proof, _, proof = final.rpartition(",p=")
        assert dict(part.split("=", 1) for part in without_proof.split(","))["r"] == nonce
        salted = hashlib.pbkdf2_hmac("sha256", fake.password.encode(), salt, ITERATIONS)
        client_key = _hmac(salted, b"Client Key")
        stored = hashlib.sha256(client_key).digest()
        auth_message = f"{bare},{server_first},{without_proof}".encode()
        signature = _hmac(stored, auth_message)
        expected = bytes(a ^ b for a, b in zip(client_key, signature))
        if not hmac.compare_digest(expected, base64.b64decode(proof)):
            with fake._lock:
                fake.auth_failures += 1
            text = f"password authentication failed for user \"{user}\" (password {fake.password})"
            self.sock.sendall(_error("28P01", text))
            return False
        server_signature = _hmac(_hmac(salted, b"Server Key"), auth_message)
        self.sock.sendall(_auth(12, b"v=" + base64.b64encode(server_signature)))
        self.sock.sendall(_auth(0))
        for name, value in (("server_version", "16.4"), ("client_encoding", "UTF8"), ("server_encoding", "UTF8")):
            self.sock.sendall(_message(b"S", name.encode() + b"\0" + value.encode() + b"\0"))
        self.sock.sendall(_message(b"K", struct.pack(">ii", 4242, 99)))
        self.sock.sendall(_message(b"Z", b"I"))
        return True

    # -- the session ----------------------------------------------------------

    def _serve(self, fake: FakePostgres) -> None:
        failed = False
        while True:
            kind, body = self._typed()
            if kind == b"X":
                return
            if kind == b"S":
                failed = False
                self.sock.sendall(_message(b"Z", b"I"))
                continue
            if failed:
                continue
            if kind == b"P":
                name, _, rest = body.partition(b"\0")
                text, _, _ = rest.partition(b"\0")
                sql = text.decode()
                self._record(fake, sql)
                self._statement = fake._columns_of(sql)
                if self._statement is None:
                    failed = True
                    self.sock.sendall(_error("42P01", f"relation does not exist: {sql}"))
                else:
                    self.sock.sendall(_message(b"1"))
            elif kind == b"D":
                columns = self._statement[0]
                self.sock.sendall(_message(b"t", struct.pack(">h", 0)))
                if columns:
                    self.sock.sendall(self._row_description(columns))
                else:
                    self.sock.sendall(_message(b"n"))
            elif kind == b"Q":
                self._simple(fake, body.rstrip(b"\0").decode())
            else:
                raise ValueError(f"message {kind!r}")

    def _record(self, fake: FakePostgres, sql: str) -> None:
        with fake._lock:
            fake.sql.append(sql)
            fake.ordered.append((self.number, sql))
            self.log.append(sql)

    def _row_description(self, columns: list[tuple[str, str]]) -> bytes:
        body = struct.pack(">h", len(columns))
        for name, type_name in columns:
            oid, length, _ = _TYPES[type_name]
            body += name.encode() + b"\0" + struct.pack(">ihihih", 0, 0, oid, length, -1, 0)
        return _message(b"T", body)

    def _simple(self, fake: FakePostgres, sql: str) -> None:
        self._record(fake, sql)
        word = sql.split(None, 1)[0].upper() if sql.strip() else ""
        if word == "BEGIN":
            self.sock.sendall(_message(b"C", b"BEGIN\0") + _message(b"Z", b"T"))
            return
        if word in ("COMMIT", "ROLLBACK"):
            self.sock.sendall(_message(b"C", word.encode() + b"\0") + _message(b"Z", b"I"))
            return
        if word == "SET":
            self._set_snapshot(fake, sql)
            return
        text = fake._text_answer(sql)
        if text is not None:
            names, rows = text
            body = struct.pack(">h", len(names))
            for name in names:
                body += name.encode() + b"\0" + struct.pack(">ihihih", 0, 0, 25, -1, -1, 0)
            out = _message(b"T", body)
            for row in rows:
                data = struct.pack(">h", len(row))
                for value in row:
                    if value is None:
                        data += struct.pack(">i", -1)
                    else:
                        data += struct.pack(">i", len(value.encode())) + value.encode()
                out += _message(b"D", data)
            out += _message(b"C", f"SELECT {len(rows)}\0".encode()) + _message(b"Z", b"T")
            self.sock.sendall(out)
            return
        served = fake._copy_of(sql)
        if served is None:
            self.sock.sendall(_error("42601", "unsupported statement") + _message(b"Z", b"I"))
            return
        columns, rows = served
        out = _message(b"H", struct.pack(">bh", 1, len(columns)) + b"\0\1" * len(columns))
        data = b"PGCOPY\n\xff\r\n\0" + struct.pack(">ii", 0, 0)
        for row in rows:
            data += struct.pack(">h", len(columns))
            for (_, type_name), value in zip(columns, row):
                if value is None:
                    data += struct.pack(">i", -1)
                else:
                    encoded = _TYPES[type_name][2](value)
                    data += struct.pack(">i", len(encoded)) + encoded
        data += struct.pack(">h", -1)
        out += _message(b"d", data) + _message(b"c")
        out += _message(b"C", f"COPY {len(rows)}\0".encode()) + _message(b"Z", b"T")
        self.sock.sendall(out)

    def _set_snapshot(self, fake: FakePostgres, sql: str) -> None:
        match = _SET_SNAPSHOT.fullmatch(sql)
        if match is None:
            self.sock.sendall(_error("42601", "unsupported statement") + _message(b"Z", b"I"))
        elif match.group(1) in fake.exported:
            self.sock.sendall(_message(b"C", b"SET\0") + _message(b"Z", b"T"))
        else:
            text = f"invalid snapshot identifier: \"{match.group(1)}\""
            self.sock.sendall(_error("22023", text, "ERROR") + _message(b"Z", b"E"))


class _Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    fake: FakePostgres


class FakePostgres:
    """The server. Use it as a context manager; `port` is the loopback port."""

    def __init__(
        self,
        password: str,
        tables: dict[str, tuple[list[tuple[str, str]], list[tuple]]] | None = None,
        queries: dict[str, tuple[list[tuple[str, str]], list[tuple]]] | None = None,
        certificate: tuple[str, str] | None = None,
        pages: dict[str, tuple[str, int]] | None = None,
    ) -> None:
        self.password = password
        self.tables = tables or {}
        self.queries = queries or {}
        self.pages = pages or {}
        self.sql: list[str] = []
        self.connections: list[list[str]] = []
        self.ordered: list[tuple[int, str]] = []
        self.exported: list[str] = []
        self.forget_exports = False
        self.startups: list[tuple[str, str]] = []
        self.errors: list[str] = []
        self.auth_failures = 0
        self.refused_tls = 0
        self._lock = threading.Lock()
        self._context = None
        if certificate is not None:
            self._context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self._context.minimum_version = ssl.TLSVersion.TLSv1_2
            self._context.load_cert_chain(certificate[0], certificate[1])
        self._server = _Server(("127.0.0.1", 0), _Handler)
        self._server.fake = self
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        self.port = self._server.server_address[1]

    def close(self) -> None:
        self._server.shutdown()
        self._server.server_close()
        self._thread.join()

    def __enter__(self) -> FakePostgres:
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def _columns_of(self, sql: str) -> tuple[list[tuple[str, str]], list[tuple]] | None:
        table = _TABLE_SELECT.fullmatch(sql)
        if table is not None:
            return self.tables.get(f"{_plain(table.group(1))}.{_plain(table.group(2))}")
        bounds = _BOUNDS.fullmatch(sql)
        if bounds is not None:
            served = self.queries.get(bounds.group(3))
            if served is None or _plain(bounds.group(1)) != _plain(bounds.group(2)):
                return None
            if _plain(bounds.group(1)) not in [name for name, _ in served[0]]:
                return None
            return [("min", "int8"), ("max", "int8")], []
        return self.queries.get(sql)

    def _text_answer(self, sql: str) -> tuple[list[str], list[tuple[str | None, ...]]] | None:
        """The column names and text rows of a simple query answered as text."""
        pages = _PAGES.fullmatch(sql)
        if pages is not None:
            name = pages.group(1).replace("\\\\", "\\").replace("''", "'")
            table = _TABLE_SELECT.fullmatch(f"SELECT * FROM {name}")
            if table is None:
                return None
            kind, count = self.pages.get(f"{_plain(table.group(1))}.{_plain(table.group(2))}", ("r", 0))
            return ["relkind", "relpages"], [(kind, str(count))]
        if sql == "SELECT pg_export_snapshot()":
            with self._lock:
                if not self.forget_exports:
                    self.exported.append(_EXPORTED)
            return ["pg_export_snapshot"], [(_EXPORTED,)]
        bounds = _BOUNDS.fullmatch(sql)
        if bounds is not None and self._columns_of(sql) is not None:
            served = self.queries[bounds.group(3)]
            index = [name for name, _ in served[0]].index(_plain(bounds.group(1)))
            values = [row[index] for row in served[1] if row[index] is not None]
            if not values:
                return ["min", "max"], [(None, None)]
            return ["min", "max"], [(str(min(values)), str(max(values)))]
        return None

    def _copy_of(self, sql: str) -> tuple[list[tuple[str, str]], list[tuple]] | None:
        table = _COPY_TABLE.fullmatch(sql)
        if table is not None:
            key = f"{_plain(table.group(2))}.{_plain(table.group(3))}"
            served = self.tables.get(key)
            if served is None:
                return None
            have = [name for name, _ in served[0]]
            wanted = [_unquote(c) for c in re.findall(r'"(?:[^"]|"")*"', table.group(1))]
            index = [have.index(name) for name in wanted]
            rows = served[1]
            if table.group(4) is not None:
                pages = self.pages.get(key, ("r", 0))[1]
                keep = _page_filter(table.group(4))
                if keep is None:
                    return None
                rows = [
                    row
                    for i, row in enumerate(rows)
                    if keep(i * pages // len(rows) if pages > 0 else 0)
                ]
            if table.group(5) is not None:
                rows = rows[: int(table.group(5))]
            return [served[0][i] for i in index], [tuple(row[i] for i in index) for row in rows]
        part = _COPY_PARTITION.fullmatch(sql)
        if part is not None:
            served = self.queries.get(part.group(1))
            if served is None:
                return None
            name = _plain(part.group(2))
            names = [n for n, _ in served[0]]
            keep = _value_filter(part.group(2), part.group(3))
            if name not in names or keep is None:
                return None
            at = names.index(name)
            return served[0], [row for row in served[1] if keep(row[at])]
        query = _COPY_QUERY.fullmatch(sql)
        if query is not None:
            return self.queries.get(query.group(1))
        return None


def _page_filter(text: str):
    """The test of a page number for the ctid range `text`, None when it is no range the client sends."""
    first = _CTID_RANGES[0].fullmatch(text)
    if first is not None:
        return lambda page: page < int(first.group(1))
    middle = _CTID_RANGES[1].fullmatch(text)
    if middle is not None:
        return lambda page: int(middle.group(1)) <= page < int(middle.group(2))
    last = _CTID_RANGES[2].fullmatch(text)
    if last is not None:
        return lambda page: page >= int(last.group(1))
    return None


def _value_filter(quoted: str, text: str):
    """The test of a column's value for the range `text` of the column written
    `quoted` (inside its double quotes), None when it is no range the client sends."""
    column = f'"{quoted}"'
    first = re.fullmatch(f"< (-?\\d+) OR {re.escape(column)} IS NULL", text)
    if first is not None:
        return lambda v: v is None or v < int(first.group(1))
    middle = re.fullmatch(f">= (-?\\d+) AND {re.escape(column)} < (-?\\d+)", text)
    if middle is not None:
        return lambda v: v is not None and int(middle.group(1)) <= v < int(middle.group(2))
    last = re.fullmatch(f">= (-?\\d+)", text)
    if last is not None:
        return lambda v: v is not None and v >= int(last.group(1))
    return None
