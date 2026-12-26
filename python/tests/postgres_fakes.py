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
- `Terminate`.

A table is `{"schema.table": (columns, rows)}` and a query text maps to the
same pair, `columns` being `[(name, type)]` for the types `int8`, `int4`,
`text`, `float8` and `bool`, and `rows` tuples of Python values (None is
NULL). Every SQL text a connection sent is in `FakePostgres.sql`, in order,
and the user and database of every startup in `FakePostgres.startups`. A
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
_COPY_TABLE = re.compile(r'COPY \(SELECT ((?:"(?:[^"]|"")*"(?:, )?)+) FROM "((?:[^"]|"")*)"\."((?:[^"]|"")*)"(?: LIMIT (\d+))?\) TO STDOUT \(FORMAT binary\)')
_COPY_QUERY = re.compile(r"COPY \((.*?)\n?\) TO STDOUT \(FORMAT binary\)", re.DOTALL)


def _message(kind: bytes, body: bytes = b"") -> bytes:
    return kind + struct.pack(">i", len(body) + 4) + body


def _error(sqlstate: str, text: str) -> bytes:
    fields = b"SFATAL\0VFATAL\0C" + sqlstate.encode() + b"\0M" + text.encode() + b"\0\0"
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
                with fake._lock:
                    fake.sql.append(sql)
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

    def _row_description(self, columns: list[tuple[str, str]]) -> bytes:
        body = struct.pack(">h", len(columns))
        for name, type_name in columns:
            oid, length, _ = _TYPES[type_name]
            body += name.encode() + b"\0" + struct.pack(">ihihih", 0, 0, oid, length, -1, 0)
        return _message(b"T", body)

    def _simple(self, fake: FakePostgres, sql: str) -> None:
        with fake._lock:
            fake.sql.append(sql)
        word = sql.split(None, 1)[0].upper() if sql.strip() else ""
        if word == "BEGIN":
            self.sock.sendall(_message(b"C", b"BEGIN\0") + _message(b"Z", b"T"))
            return
        if word in ("COMMIT", "ROLLBACK"):
            self.sock.sendall(_message(b"C", word.encode() + b"\0") + _message(b"Z", b"I"))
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
    ) -> None:
        self.password = password
        self.tables = tables or {}
        self.queries = queries or {}
        self.sql: list[str] = []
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
        return self.queries.get(sql)

    def _copy_of(self, sql: str) -> tuple[list[tuple[str, str]], list[tuple]] | None:
        table = _COPY_TABLE.fullmatch(sql)
        if table is not None:
            served = self.tables.get(f"{_plain(table.group(2))}.{_plain(table.group(3))}")
            if served is None:
                return None
            have = [name for name, _ in served[0]]
            wanted = [_unquote(c) for c in re.findall(r'"(?:[^"]|"")*"', table.group(1))]
            index = [have.index(name) for name in wanted]
            rows = served[1] if table.group(4) is None else served[1][: int(table.group(4))]
            return [served[0][i] for i in index], [tuple(row[i] for i in index) for row in rows]
        query = _COPY_QUERY.fullmatch(sql)
        if query is not None:
            return self.queries.get(query.group(1))
        return None
