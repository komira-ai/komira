"""A loopback stand-in of a MySQL server, for tests that read a table or a
query with `komira.read_sql*` and `komira.pl.read_database*` through libkomira.

`FakeMysql(user, password, database, tables, queries, certificate)` listens on
127.0.0.1, on a port the kernel picks (port 0), and serves each connection on a
thread of its own. It speaks what komira's MySQL client sends:

- the v10 greeting, with `CLIENT_SSL` or without it (`tls=False`), then the
  SSLRequest and a TLS handshake with the server certificate and key given (a
  test passes http_core's committed leaf pair);
- the handshake response, and `caching_sha2_password` authentication: the
  fast-path scramble of the greeting's nonce is checked against `password`, and
  a right one is answered `0x01 0x03` and OK; a wrong scramble, or another
  user, is ERR 1045 (#28000) whose text holds the user and the password it was
  given, so that a test sees a client that copies a server's text into its
  message; a database other than `database` is ERR 1049 (#42000). With
  `auth="native"` the server asks for `mysql_native_password` instead, by an
  auth switch;
- `COM_QUERY` of exactly these texts: the session setup (`SET SESSION ...`,
  `SET TRANSACTION ...`, `START TRANSACTION ...`, `COMMIT`), answered OK; the
  two information_schema selects of a table, answered from `tables`; the
  `SELECT` of a table's columns (the backticked column list, an optional `WHERE`
  recorded as text and not applied, an optional `LIMIT` applied); and a text of
  `queries`. Any other text is ERR 1064 (#42000);
- `COM_STMT_PREPARE` of a text of `queries` (its result column definitions;
  any other text is ERR 1064), `COM_STMT_CLOSE` and `COM_QUIT`.

A table is `{name: (engine, columns, rows)}` and a query text maps to
`(columns, rows)`, `columns` being `[(name, DATA_TYPE, COLUMN_TYPE,
NUMERIC_PRECISION, NUMERIC_SCALE, COLLATION_NAME)]` as information_schema
holds them, and `rows` tuples of Python values (None is NULL; a `Decimal`, an
`int`, a `float`, a `str`, `bytes`, a `date` or a `datetime` is written as the
text MySQL writes). The column definitions the server answers (type code,
flags, length, decimals, character set) are worked out from the same tuple.
Every command each connection sent is in `FakeMysql.log`, a list with one list
of `(kind, text)` per connection, in connection order; `kind` is `query`,
`prepare`, `close` or `quit`. `commands(i)` and `queries_of(i)` wait until the
server has finished with connection `i`, so they hold all of what it sent. A connection the fake cannot answer is closed and
its reason is in `FakeMysql.errors`.
"""

from __future__ import annotations

import datetime
import decimal
import hashlib
import os
import re
import socketserver
import ssl
import struct
import threading

CLIENT_SSL = 0x0800
SESSION = "SET SESSION sql_mode = CONCAT_WS(',', NULLIF(@@SESSION.sql_mode, ''), 'NO_BACKSLASH_ESCAPES'), time_zone = '+00:00'"
ISOLATION = "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ"
START = "START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY"
COMMIT = "COMMIT"
OK_TEXTS = (SESSION, ISOLATION, START, COMMIT)

_LITERAL = r"'((?:[^']|'')*)'"
_TABLE_META = re.compile(
    r"SELECT TABLE_NAME, TABLE_TYPE, ENGINE FROM information_schema\.TABLES "
    r"WHERE TABLE_SCHEMA = DATABASE\(\) AND TABLE_NAME = " + _LITERAL
)
_COLUMN_META = re.compile(
    r"SELECT COLUMN_NAME, DATA_TYPE, COLUMN_TYPE, NUMERIC_PRECISION, NUMERIC_SCALE, COLLATION_NAME "
    r"FROM information_schema\.COLUMNS WHERE TABLE_SCHEMA = DATABASE\(\) AND TABLE_NAME = " + _LITERAL
    + r" ORDER BY ORDINAL_POSITION"
)
_IDENT = r"`(?:[^`]|``)*`"
_SELECT = re.compile(
    r"SELECT ((?:" + _IDENT + r"(?:, )?)+) FROM (" + _IDENT + r")(?: WHERE (.*?))?(?: LIMIT (\d+))?", re.DOTALL
)

# DATA_TYPE -> (type code, an unsigned flag applies)
_INTEGERS = {"tinyint": 1, "smallint": 2, "mediumint": 9, "int": 3, "bigint": 8}
_TEXTS = {"char": 254, "varchar": 253, "text": 252, "tinytext": 249, "mediumtext": 250, "longtext": 251}
_BLOBS = {"binary": 254, "varbinary": 253, "blob": 252, "tinyblob": 249, "mediumblob": 250, "longblob": 251}
_OTHERS = {"float": 4, "double": 5, "date": 10, "datetime": 12, "timestamp": 7, "year": 13, "json": 245, "time": 11}
_UNSIGNED = 32
_BINARY_CHARSET = 63
_TEXT_CHARSET = 255


class _Done(Exception):
    """The client is finished with the connection."""


def definition(column: tuple) -> tuple[int, int, int, int, int]:
    """`(type code, flags, length, decimals, charset)`, the column definition of
    an information_schema column tuple."""
    _, data_type, column_type, precision, scale, _ = column
    unsigned = " unsigned" in column_type
    flags = _UNSIGNED if unsigned else 0
    if data_type in _INTEGERS:
        length = 1 if column_type.startswith("tinyint(1)") else 11
        return _INTEGERS[data_type], flags, length, 0, _BINARY_CHARSET
    if data_type == "bit":
        return 16, 0, int(column_type[4:-1]), 0, _BINARY_CHARSET
    if data_type == "decimal":
        length = precision + (1 if scale > 0 else 0) + (0 if unsigned else 1)
        return 246, flags, length, scale, _BINARY_CHARSET
    if data_type in _TEXTS:
        return _TEXTS[data_type], 0, 255, 0, _TEXT_CHARSET
    if data_type in _BLOBS:
        return _BLOBS[data_type], 0, 255, 0, _BINARY_CHARSET
    if data_type == "enum":
        return 254, 256, 16, 0, _TEXT_CHARSET
    if data_type == "set":
        return 254, 2048, 16, 0, _TEXT_CHARSET
    return _OTHERS[data_type], flags, 0, 0, _BINARY_CHARSET


def _text(value: object) -> bytes | None:
    if value is None:
        return None
    if isinstance(value, bytes):
        return value
    if isinstance(value, bool):
        return b"1" if value else b"0"
    if isinstance(value, datetime.datetime):
        return value.isoformat(sep=" ").encode()
    if isinstance(value, datetime.date):
        return value.isoformat().encode()
    if isinstance(value, float):
        return repr(value).encode()
    if isinstance(value, (decimal.Decimal, int, str)):
        return str(value).encode()
    raise TypeError(type(value))


def _lenenc(n: int) -> bytes:
    if n < 251:
        return bytes([n])
    if n < 1 << 16:
        return b"\xfc" + struct.pack("<H", n)
    if n < 1 << 24:
        return b"\xfd" + struct.pack("<I", n)[:3]
    return b"\xfe" + struct.pack("<Q", n)


def _lenenc_str(value: bytes | str) -> bytes:
    data = value.encode() if isinstance(value, str) else value
    return _lenenc(len(data)) + data


def _unquote(name: str) -> str:
    """An identifier as it was written inside backticks."""
    return name[1:-1].replace("``", "`")


def _definition_packet(name: str, code: int, flags: int, length: int, decimals: int, charset: int) -> bytes:
    return (
        _lenenc_str("def")
        + _lenenc_str("")
        + _lenenc_str("")
        + _lenenc_str("")
        + _lenenc_str(name)
        + _lenenc_str(name)
        + b"\x0c"
        + struct.pack("<HIBHB", charset, length, code, flags, decimals)
        + b"\x00\x00"
    )


_OK = b"\x00\x00\x00\x02\x00\x00\x00"
_EOF = b"\xfe\x00\x00\x02\x00"


def _err(number: int, sqlstate: str, text: str) -> bytes:
    return b"\xff" + struct.pack("<H", number) + b"#" + sqlstate.encode() + text.encode()


class _Handler(socketserver.BaseRequestHandler):
    server: _Server

    def handle(self) -> None:
        fake = self.server.fake
        self.sock = self.request
        with fake._lock:
            self.commands: list[tuple[str, str]] = []
            fake.log.append(self.commands)
            self.done = threading.Event()
            fake._done.append(self.done)
        try:
            if self._login(fake):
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
            self.done.set()

    # -- packets --------------------------------------------------------------

    def _read(self, n: int) -> bytes:
        out = b""
        while len(out) < n:
            chunk = self.sock.recv(n - len(out))
            if not chunk:
                raise _Done()
            out += chunk
        return out

    def _packet(self) -> tuple[int, bytes]:
        header = self._read(4)
        size = header[0] | header[1] << 8 | header[2] << 16
        return header[3], self._read(size)

    def _send(self, seq: int, payload: bytes) -> int:
        self.sock.sendall(struct.pack("<I", len(payload))[:3] + bytes([seq & 0xFF]) + payload)
        return seq + 1

    # -- the login ------------------------------------------------------------

    def _login(self, fake: FakeMysql) -> bool:
        nonce = os.urandom(20)
        caps_low = 0xFFFF if fake._context is not None else 0xFFFF & ~CLIENT_SSL
        greeting = (
            b"\x0a8.4.3\x00"
            + struct.pack("<I", 7)
            + nonce[:8]
            + b"\x00"
            + struct.pack("<HBHH", caps_low, 0xFF, 2, 0xDFFF)
            + b"\x15"
            + b"\x00" * 10
            + nonce[8:]
            + b"\x00"
            + b"caching_sha2_password\x00"
        )
        self._send(0, greeting)
        _, request = self._packet()  # the SSLRequest; a client that refuses TLS sends nothing
        assert len(request) == 32, len(request)
        self.sock = fake._context.wrap_socket(self.sock, server_side=True)
        seq, response = self._packet()
        end = response.index(b"\0", 32)
        user = response[32:end].decode()
        size = response[end + 1]
        scramble = response[end + 2 : end + 2 + size]
        rest = response[end + 2 + size :]
        database = rest[: rest.index(b"\0")].decode()
        if fake.auth == "native":
            self._send(seq + 1, b"\xfemysql_native_password\x00" + nonce + b"\x00")
            return False
        expected = _scramble(fake.password.encode(), nonce)
        if user != fake.user or scramble != expected:
            with fake._lock:
                fake.auth_failures += 1
            text = f"Access denied for user '{user}'@'127.0.0.1' (using password: YES, password {fake.password})"
            self._send(seq + 1, _err(1045, "28000", text))
            return False
        if database != fake.database:
            self._send(seq + 1, _err(1049, "42000", f"Unknown database '{database}'"))
            return False
        seq = self._send(seq + 1, b"\x01\x03")
        self._send(seq, _OK)
        return True

    # -- the commands ---------------------------------------------------------

    def _serve(self, fake: FakeMysql) -> None:
        statements = 0
        while True:
            _, payload = self._packet()
            kind, body = payload[0], payload[1:].decode(errors="replace")
            if kind == 0x01:
                self._record("quit", "")
                return
            if kind == 0x19:
                self._record("close", "")
                continue
            if kind == 0x03:
                self._record("query", body)
                self._query(fake, body)
            elif kind == 0x16:
                self._record("prepare", body)
                statements += 1
                self._prepare(fake, body, statements)
            else:
                raise ValueError(f"command {kind}")

    def _record(self, kind: str, text: str) -> None:
        with self.server.fake._lock:
            self.commands.append((kind, text))

    def _resultset(self, columns: list[tuple[str, int, int, int, int, int]], rows: list[list[bytes | None]]) -> None:
        seq = self._send(1, _lenenc(len(columns)))
        for column in columns:
            seq = self._send(seq, _definition_packet(*column))
        seq = self._send(seq, _EOF)
        for row in rows:
            seq = self._send(seq, b"".join(b"\xfb" if v is None else _lenenc_str(v) for v in row))
        self._send(seq, _EOF)

    def _strings(self, names: list[str], rows: list[list[object]]) -> None:
        self._resultset([(n, 253, 0, 255, 0, _TEXT_CHARSET) for n in names], [[_text(v) for v in row] for row in rows])

    def _prepare(self, fake: FakeMysql, sql: str, statement: int) -> None:
        served = fake.queries.get(sql)
        if served is None:
            self._send(1, _err(1064, "42000", f"You have an error in your SQL syntax near '{sql}'"))
            return
        columns = served[0]
        seq = self._send(1, b"\x00" + struct.pack("<IHHBH", statement, len(columns), 0, 0, 0))
        if columns:
            for column in columns:
                seq = self._send(seq, _definition_packet(column[0], *definition(column)))
            self._send(seq, _EOF)

    def _query(self, fake: FakeMysql, sql: str) -> None:
        if sql in OK_TEXTS:
            self._send(1, _OK)
            return
        meta = _TABLE_META.fullmatch(sql)
        if meta is not None:
            name = meta.group(1).replace("''", "'")
            found = [(n, t) for n, t in fake.tables.items() if n.lower() == name.lower()]
            self._strings(["TABLE_NAME", "TABLE_TYPE", "ENGINE"], [[n, "BASE TABLE", t[0]] for n, t in found])
            return
        meta = _COLUMN_META.fullmatch(sql)
        if meta is not None:
            table = fake.tables.get(meta.group(1).replace("''", "'"))
            columns = [] if table is None else table[1]
            self._strings(
                ["COLUMN_NAME", "DATA_TYPE", "COLUMN_TYPE", "NUMERIC_PRECISION", "NUMERIC_SCALE", "COLLATION_NAME"],
                [list(c) for c in columns],
            )
            return
        select = _SELECT.fullmatch(sql)
        if select is not None and _unquote(select.group(2)) in fake.tables:
            _, columns, rows = fake.tables[_unquote(select.group(2))]
            names = [c[0] for c in columns]
            wanted = [_unquote(c) for c in re.findall(_IDENT, select.group(1))]
            index = [names.index(w) for w in wanted]
            kept = rows if select.group(4) is None else rows[: int(select.group(4))]
            self._resultset(
                [(columns[i][0], *definition(columns[i])) for i in index],
                [[_text(row[i]) for i in index] for row in kept],
            )
            return
        served = fake.queries.get(sql)
        if served is None:
            self._send(1, _err(1064, "42000", f"You have an error in your SQL syntax near '{sql}'"))
            return
        columns, rows = served
        self._resultset(
            [(c[0], *definition(c)) for c in columns], [[_text(v) for v in row] for row in rows]
        )


def _scramble(password: bytes, nonce: bytes) -> bytes:
    """The caching_sha2_password fast-path response:
    SHA256(password) XOR SHA256(SHA256(SHA256(password)) + nonce)."""
    one = hashlib.sha256(password).digest()
    two = hashlib.sha256(one).digest()
    digest = hashlib.sha256(two + nonce).digest()
    return bytes(a ^ b for a, b in zip(one, digest))


class _Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    fake: FakeMysql


class FakeMysql:
    """The server. Use it as a context manager; `port` is the loopback port."""

    def __init__(
        self,
        user: str,
        password: str,
        database: str,
        tables: dict[str, tuple[str | None, list[tuple], list[tuple]]] | None = None,
        queries: dict[str, tuple[list[tuple], list[tuple]]] | None = None,
        certificate: tuple[str, str] | None = None,
        auth: str = "fast",
    ) -> None:
        self.user = user
        self.password = password
        self.database = database
        self.tables = tables or {}
        self.queries = queries or {}
        self.auth = auth
        self.log: list[list[tuple[str, str]]] = []
        self._done: list[threading.Event] = []
        self.errors: list[str] = []
        self.auth_failures = 0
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

    def __enter__(self) -> FakeMysql:
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def commands(self, connection: int) -> list[tuple[str, str]]:
        """Every command connection number `connection` (from 0) sent, in order,
        once the server has finished with that connection (the client's
        `COM_QUIT` or hang-up)."""
        assert self._done[connection].wait(30), "the connection did not end"
        with self._lock:
            return list(self.log[connection])

    def queries_of(self, connection: int) -> list[str]:
        """The `COM_QUERY` texts of one connection, as `commands` waits for them."""
        return [text for kind, text in self.commands(connection) if kind == "query"]

    def all_texts(self) -> list[str]:
        """Every query and prepare text of every connection that has ended."""
        for done in list(self._done):
            assert done.wait(30), "a connection did not end"
        with self._lock:
            return [text for commands in self.log for kind, text in commands if kind in ("query", "prepare")]
