# =============================================================================
# db_postgres/wire/pg_listen.mojo — LISTEN and NOTIFY
# =============================================================================
#
# Postgres delivers a notice (`NOTIFY`, `pg_notify`) to every session that
# listens on its channel when it is sent, in the order sent, and to none that
# listens later. It arrives as a NotificationResponse ('A': the sender's
# process id, the channel, the payload), between or inside the replies of
# whatever the session runs.
#
# `PgListener` is a session of its own that listens on a fixed set of
# channels. Each `next` answers the next thing it heard (`PgHeard`):
#
#   - LISTENING: a connection was handed in (`listen_on`, the first time or
#     again) and listens on every channel. A notice sent while there was none
#     was missed, so whoever waits on one is to look again. The caller makes
#     the connection, with the listener's `config()`:
#     `listener.listen_on(reactor, PgConnection.connect(reactor,
#     listener.config()))`.
#   - NOTICE: a notice of a channel listened on, the oldest one received
#     first.
#   - QUIET: nothing came within the wait, and the connection answered its
#     `LISTEN` again, so a connection that closed while it waited (which a
#     wait alone does not tell apart from a quiet one) is found.
#   - LOST: the connection failed, or there is none; it is dropped, and
#     every `next` answers LOST until a new one is handed in. Notices received
#     and not yet handed out go with it.
#
# Each `next` that finds no notice waiting runs one round: it waits at most
# `wait_ms` for the socket to become readable (not at all when bytes are
# already buffered), then sends every channel's `LISTEN` again and reads to
# ReadyForQuery, keeping each notice it meets. The round is how notices are
# read: a notice that arrives during the wait ends the wait early, and the
# `LISTEN` reply carries it in. `LISTEN` on a channel already listened on is a
# no-op on the server.
#
# Bounded by construction: at most `PG_LISTEN_PENDING_CAP` notices wait to be
# handed out. One past that is dropped, and the listener answers LISTENING
# (look again) in place of the notices it kept, as after a reconnect. A round
# reads at most one message per channel plus `_ROUND_SLACK` before
# ReadyForQuery, or the connection is dropped (LOST).
#
# `pg_notify` sends notices on any session, in one statement:
# `SELECT pg_notify(c, p) FROM unnest($1::text[], $2::text[]) AS n(c, p)`.
#
# The listener blocks its thread in `wait_ms` (poll(2) on the socket); its
# reads and writes park on the caller's reactor as `PgConnection`'s do.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.runtime_trait import Runtime

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgConfig
from db_postgres.wire.pg_types import PgError, PgValue
from db_postgres.wire.pgwire import (
    BackendMessage,
    owned_utf8_string,
    parse_error_fields,
    read_i32_be,
    MSG_ERROR,
    MSG_NOTIFICATION,
    MSG_READY,
)

# What `PgListener.next` heard (`PgHeard.kind`).
comptime PG_HEARD_LISTENING: UInt8 = 0
comptime PG_HEARD_NOTICE: UInt8 = 1
comptime PG_HEARD_QUIET: UInt8 = 2
comptime PG_HEARD_LOST: UInt8 = 3

# The most notices a listener keeps waiting to be handed out.
comptime PG_LISTEN_PENDING_CAP: Int = 1024

# The most messages one LISTEN round reads before ReadyForQuery, past one per
# channel (its CommandComplete): room for four full queues of notices.
comptime _ROUND_SLACK: Int = 4 * PG_LISTEN_PENDING_CAP

comptime _NOTIFY_SQL = (
    "SELECT pg_notify(c, p) FROM unnest($1::text[], $2::text[]) AS n(c, p)"
)


struct PgNotice(Copyable, Movable):
    """One notice: the sending session's process id, the channel and the
    payload."""

    var pid: Int32
    var channel: String
    var payload: String

    def __init__(out self, pid: Int32, var channel: String, var payload: String):
        self.pid = pid
        self.channel = channel^
        self.payload = payload^


struct PgHeard(Copyable, Movable):
    """What `PgListener.next` heard: `kind` is one of `PG_HEARD_*`; `notice`
    is set for `PG_HEARD_NOTICE`, `error` (what failed) for `PG_HEARD_LOST`."""

    var kind: UInt8
    var notice: Optional[PgNotice]
    var error: String

    def __init__(
        out self, kind: UInt8, var notice: Optional[PgNotice], var error: String
    ):
        self.kind = kind
        self.notice = notice^
        self.error = error^

    @staticmethod
    def listening() -> PgHeard:
        return PgHeard(PG_HEARD_LISTENING, Optional[PgNotice](), String(""))

    @staticmethod
    def heard(var notice: PgNotice) -> PgHeard:
        return PgHeard(
            PG_HEARD_NOTICE, Optional[PgNotice](notice^), String("")
        )

    @staticmethod
    def quiet() -> PgHeard:
        return PgHeard(PG_HEARD_QUIET, Optional[PgNotice](), String(""))

    @staticmethod
    def lost(var error: String) -> PgHeard:
        return PgHeard(PG_HEARD_LOST, Optional[PgNotice](), error^)


def pg_listen_sql(channels: List[String]) -> String:
    """`LISTEN "<channel>";` for each channel, in order, as one simple query.
    Each name is a quoted identifier (a `"` in it doubled), so it is taken
    as written, case included."""
    var sql = String("")
    for channel in channels:
        sql += 'LISTEN "' + channel.replace('"', '""') + '";'
    return sql^


def pg_notification(msg: BackendMessage) raises -> PgNotice:
    """The notice a NotificationResponse carries: Int32 process id, then the
    channel and the payload, each NUL-terminated. A body that ends early
    raises."""
    var n = len(msg.body)
    if n < 4:
        raise Error("pgwire: NotificationResponse truncated: no process id")
    var pid = read_i32_be(Span[UInt8](msg.body), 0)
    var channel = List[UInt8]()
    var i = 4
    while i < n and msg.body[i] != 0:
        channel.append(msg.body[i])
        i += 1
    if i >= n:
        raise Error("pgwire: NotificationResponse truncated: in the channel")
    i += 1
    var payload = List[UInt8]()
    while i < n and msg.body[i] != 0:
        payload.append(msg.body[i])
        i += 1
    if i >= n:
        raise Error("pgwire: NotificationResponse truncated: in the payload")
    return PgNotice(pid, owned_utf8_string(channel), owned_utf8_string(payload))


def pg_notify[
    RT: Runtime,
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    channels: List[String],
    payloads: List[String],
) raises:
    """Send one notice for each channel and payload at the same index, in
    order, in one statement on `conn`. Postgres delivers them when the
    session's transaction commits (at once outside one). Nothing is sent for
    no notices; lists of different lengths are refused."""
    if len(channels) != len(payloads):
        raise Error(
            "pg_notify: "
            + String(len(channels))
            + " channels and "
            + String(len(payloads))
            + " payloads"
        )
    if len(channels) == 0:
        return
    var stmt = conn.prepare[RT](reactor, String(_NOTIFY_SQL))
    var params = List[PgValue]()
    params.append(PgValue.text_array(channels))
    params.append(PgValue.text_array(payloads))
    _ = conn.execute_prepared[RT](reactor, stmt, params)
    conn.close_prepared[RT](reactor, stmt)


struct PgListener(Movable):
    """A session of its own that listens on a fixed set of channels (see the
    module header). Nothing is connected until a connection made with
    `config()` is handed to `listen_on`."""

    var _config: PgConfig
    var _listen: String
    var _round_cap: Int
    var _conn: Optional[PgConnection]
    var _pending: List[PgNotice]
    var _missed: Bool

    def __init__(out self, var config: PgConfig, channels: List[String]) raises:
        """A listener on `channels` of the database `config` names. A channel
        that is empty or holds a NUL byte, or no channel at all, is
        refused."""
        if len(channels) == 0:
            raise Error("PgListener: no channel to listen on")
        for channel in channels:
            var bytes = channel.as_bytes()
            if len(bytes) == 0:
                raise Error("PgListener: a channel name is empty")
            for b in bytes:
                if b == 0:
                    raise Error("PgListener: a channel name holds a NUL byte")
        # The listener's session runs only its `LISTEN`s: the limits and the
        # synchronous_commit check of the sessions that write are left off it
        # (the startup options stay).
        self._config = config^
        self._config.session.statement_timeout_ms = Optional[UInt32]()
        self._config.session.lock_timeout_ms = Optional[UInt32]()
        self._config.session.require_synchronous_commit = False
        self._listen = pg_listen_sql(channels)
        self._round_cap = len(channels) + _ROUND_SLACK
        self._conn = Optional[PgConnection]()
        self._pending = List[PgNotice](capacity=PG_LISTEN_PENDING_CAP)
        self._missed = False

    def config(self) -> PgConfig:
        """The config to make the listener's connection with: the one it was
        given, with its startup options, without its time limits and
        synchronous_commit check."""
        return self._config.copy()

    def connected(self) -> Bool:
        """Whether the listener holds a connection."""
        return Bool(self._conn)

    def next[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], wait_ms: Int) -> PgHeard:
        """The next thing heard. A notice already received comes first,
        without touching the connection. With no connection, LOST (hand one
        to `listen_on`). Otherwise one round:
        wait at most `wait_ms` (negative: without limit; at most 2^31-1) for
        the socket, run the `LISTEN`s again, then the first notice met
        (NOTICE), nothing (QUIET), or LOST when the connection failed."""
        if len(self._pending) > 0:
            return PgHeard.heard(self._pending.pop(0))
        if not self._conn:
            return PgHeard.lost(
                String("PgListener: not connected; hand a connection to listen_on")
            )
        var conn = self._conn.take()
        try:
            if not conn.buffered():
                # poll(2) takes an Int32: a longer wait is the longest it takes.
                var wait = min(wait_ms, Int(Int32.MAX))
                _ = wait_readable(conn.stream_fd(), Int32(-1), wait)
            self._round[RT](reactor, conn)
        except e:
            return self._lose(conn^, String(e))
        self._conn = Optional[PgConnection](conn^)
        if self._missed:
            return self._listening()
        if len(self._pending) > 0:
            return PgHeard.heard(self._pending.pop(0))
        return PgHeard.quiet()

    def listen_on[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], var conn: PgConnection) -> PgHeard:
        """Listen on every channel over `conn`, a connection just made, in
        place of any the listener held (which is closed): LISTENING, or LOST
        when the `LISTEN`s fail. Notices that arrive with their reply are
        kept for the next `next`."""
        if self._conn:
            var old = self._conn.take()
            old.close()
        self._pending.clear()
        self._missed = False
        try:
            self._round[RT](reactor, conn)
        except e:
            return self._lose(conn^, String(e))
        self._conn = Optional[PgConnection](conn^)
        return self._listening()

    def close(mut self):
        """Close the connection, if any; `next` answers LOST until a new one
        is handed to `listen_on`."""
        if self._conn:
            var old = self._conn.take()
            old.close()
        self._pending.clear()
        self._missed = False

    def _round[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], mut conn: PgConnection) raises:
        """Send every channel's `LISTEN` on `conn` and read to ReadyForQuery,
        keeping the notices met. An ErrorResponse, a malformed notice or a
        reply longer than `_round_cap` messages raises."""
        conn.send_simple_query[RT](reactor, self._listen)
        for _ in range(self._round_cap):
            var msg = conn.read_message[RT](reactor)
            if msg.msg_type == MSG_READY:
                return
            if msg.msg_type == MSG_NOTIFICATION:
                self._keep(pg_notification(msg))
            elif msg.msg_type == MSG_ERROR:
                var ef = parse_error_fields(msg)
                raise Error(
                    PgError(
                        ef.severity, ef.sqlstate, ef.message, ef.detail, False
                    ).to_string()
                )
        raise Error(
            "PgListener: LISTEN did not reach ReadyForQuery in "
            + String(self._round_cap)
            + " messages"
        )

    def _keep(mut self, var notice: PgNotice):
        """Keep `notice` for `next`, or note it missed when the queue is
        full."""
        if len(self._pending) >= PG_LISTEN_PENDING_CAP:
            self._missed = True
            return
        self._pending.append(notice^)

    def _listening(mut self) -> PgHeard:
        """LISTENING, with nothing kept from before: the caller looks
        again."""
        if self._missed:
            self._pending.clear()
            self._missed = False
        return PgHeard.listening()

    def _lose(mut self, var conn: PgConnection, var error: String) -> PgHeard:
        """Close `conn` and forget what it brought: LOST."""
        conn.close()
        self._pending.clear()
        self._missed = False
        return PgHeard.lost(error^)
