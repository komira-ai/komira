# =============================================================================
# src/relay_sdk/ids.mojo
#   The values the six calls take: the checked ids, the signal, and the
#   arguments of bridge, close and list (docs/design/environment_relay.md,
#   section 5.1).
# =============================================================================
#
# Each id is a newtype checked when it is made, against the grammar the relay
# itself applies (the `relay` library's functions, so the two cannot drift):
#
#   ShareId    `app/segment[/segment...]`         else `relay: bad_share`
#   ConnId     `c_` and 16 lowercase hex digits   else `relay: bad_conn`
#   TicketId   16 to 64 base64url characters      else `relay: bad_ticket_id`
#   BridgeId   `b_` and 16 lowercase hex digits   else `relay: bad_bridge`
#   Signal     a `ref`, and an optional `cursor`  else `relay: bad_ref`,
#                                                      `relay: bad_cursor`
#
# A subject (`sub`) is a plain String, 1 to 256 printable ASCII bytes; one
# that breaks that is refused as `relay: bad_body`, the code the relay gives a
# bad `sub` filter. The error text never repeats the value that was refused.
#
# `CloseTarget` names exactly one of a conn, a bridge, a sub or a share, by
# construction, so the SDK never sends the relay's `bad_close_target`.
# `ConnFilter` holds `list`'s optional share and sub. `BridgeOptions` holds
# the bridge's optional `idle_timeout_s` and `max_age_s`; one left out is not
# sent, and the relay applies its default (1800 s and 14400 s).
#
# ENCAPSULATION: values in and out. No pointer crosses this file's API.
# =============================================================================

from relay import conn_id_of_name, is_share_id, is_signal_cursor, is_signal_ref, is_subject, is_ticket_id


def _refuse(code: String) raises:
    raise Error(String("relay: ") + code)


def is_bridge_name(s: String) -> Bool:
    """`b_` and 16 lowercase hex digits: a bridge id as the relay writes it."""
    var b = s.as_bytes()
    if len(b) != 18 or b[0] != UInt8(ord("b")) or b[1] != UInt8(ord("_")):
        return False
    for i in range(2, 18):
        var c = b[i]
        if not ((c >= UInt8(ord("0")) and c <= UInt8(ord("9"))) or (c >= UInt8(ord("a")) and c <= UInt8(ord("f")))):
            return False
    return True


struct ShareId(Copyable, Equatable, Movable, Writable):
    """A share id: its first segment is the owning app's name."""

    var _value: String

    def __init__(out self, value: String) raises:
        """Raises `relay: bad_share` for a value outside the grammar."""
        if not is_share_id(value):
            _refuse("bad_share")
        self._value = value.copy()

    def value(self) -> String:
        return self._value.copy()

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self._value)


struct ConnId(Copyable, Equatable, Movable, Writable):
    """A connection id the relay gave: `c_` and 16 lowercase hex digits."""

    var _value: String

    def __init__(out self, value: String) raises:
        """Raises `relay: bad_conn` for a value outside the grammar."""
        if conn_id_of_name(value) < 0:
            _refuse("bad_conn")
        self._value = value.copy()

    def value(self) -> String:
        return self._value.copy()

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self._value)


struct TicketId(Copyable, Equatable, Movable, Writable):
    """A ticket's `jti`: 16 to 64 base64url characters."""

    var _value: String

    def __init__(out self, value: String) raises:
        """Raises `relay: bad_ticket_id` for a value outside the grammar."""
        if not is_ticket_id(value):
            _refuse("bad_ticket_id")
        self._value = value.copy()

    def value(self) -> String:
        return self._value.copy()

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self._value)


struct BridgeId(Copyable, Equatable, Movable, Writable):
    """A bridge id the relay gave: `b_` and 16 lowercase hex digits."""

    var _value: String

    def __init__(out self, value: String) raises:
        """Raises `relay: bad_bridge` for a value outside the grammar."""
        if not is_bridge_name(value):
            _refuse("bad_bridge")
        self._value = value.copy()

    def value(self) -> String:
        return self._value.copy()

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self._value)


def check_subject(sub: String) raises:
    """Raises `relay: bad_body` unless `sub` is 1 to 256 printable ASCII
    bytes (0x21 to 0x7E)."""
    if not is_subject(sub):
        _refuse("bad_body")


struct Signal(Copyable, Movable):
    """What `publish` and `send` push: a `ref` naming the stale thing and an
    optional `cursor` (section 6.2). The relay builds the frame; no call
    carries a payload."""

    var ref_: String
    var cursor: Optional[String]

    def __init__(out self, ref_: String, cursor: Optional[String] = None) raises:
        """Raises `relay: bad_ref` or `relay: bad_cursor` for a value
        outside its grammar."""
        if not is_signal_ref(ref_):
            _refuse("bad_ref")
        if cursor and not is_signal_cursor(cursor.value()):
            _refuse("bad_cursor")
        self.ref_ = ref_.copy()
        self.cursor = cursor.copy()


comptime CLOSE_TARGET_CONN: Int = 0
comptime CLOSE_TARGET_BRIDGE: Int = 1
comptime CLOSE_TARGET_SUB: Int = 2
comptime CLOSE_TARGET_SHARE: Int = 3


struct CloseTarget(Copyable, Movable):
    """The one thing `close` closes: make one with `conn`, `bridge`, `sub` or
    `share`. `kind()` is a `CLOSE_TARGET_*` and `value()` the id or sub."""

    var _kind: Int
    var _value: String

    def __init__(out self, *, _kind: Int, var _value: String):
        """Private: the four static constructors check the value."""
        self._kind = _kind
        self._value = _value^

    def kind(self) -> Int:
        return self._kind

    def value(self) -> String:
        return self._value.copy()

    @staticmethod
    def conn(id: ConnId) -> CloseTarget:
        return CloseTarget(_kind=CLOSE_TARGET_CONN, _value=id.value())

    @staticmethod
    def bridge(id: BridgeId) -> CloseTarget:
        return CloseTarget(_kind=CLOSE_TARGET_BRIDGE, _value=id.value())

    @staticmethod
    def sub(sub: String) raises -> CloseTarget:
        """Raises `relay: bad_body` for a sub outside its grammar."""
        check_subject(sub)
        return CloseTarget(_kind=CLOSE_TARGET_SUB, _value=sub.copy())

    @staticmethod
    def share(id: ShareId) -> CloseTarget:
        return CloseTarget(_kind=CLOSE_TARGET_SHARE, _value=id.value())

    def member(self) -> String:
        """The request member this target is sent as."""
        if self._kind == CLOSE_TARGET_CONN:
            return String("conn")
        if self._kind == CLOSE_TARGET_BRIDGE:
            return String("bridge")
        if self._kind == CLOSE_TARGET_SUB:
            return String("sub")
        return String("share")


struct ConnFilter(Copyable, Movable):
    """`list`'s filters: only the caller's connections of `share`, of `sub`,
    or both. `ConnFilter()` lists every connection of the caller."""

    var share: Optional[ShareId]
    var sub: Optional[String]

    def __init__(out self, *, share: Optional[ShareId] = None, sub: Optional[String] = None) raises:
        """Raises `relay: bad_body` for a sub outside its grammar."""
        if sub:
            check_subject(sub.value())
        self.share = share.copy()
        self.sub = sub.copy()


struct BridgeOptions(Copyable, Movable):
    """`bridge`'s optional limits in seconds. One left as None is not sent,
    and the relay applies its default."""

    var idle_timeout_s: Optional[Int]
    var max_age_s: Optional[Int]

    def __init__(out self, *, idle_timeout_s: Optional[Int] = None, max_age_s: Optional[Int] = None):
        self.idle_timeout_s = idle_timeout_s
        self.max_age_s = max_age_s
