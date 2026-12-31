# =============================================================================
# src/relay/relay_ticket.mojo
#   The connect ticket: the grammars of an app name, a share id, a ticket id
#   and a subject; the policy a ticket is checked against; the check itself;
#   and the ledger that spends each ticket once.
# =============================================================================
#
# A ticket is a compact JWS with the header `typ` `komira-relay-ticket+jwt`,
# signed by the environment's issuer (docs/design/environment_relay.md,
# section 4). The relay holds only the issuer's public keys, as a `jose`
# `JwsVerifier` pinned to one algorithm. `check_ticket` runs the checks of
# section 4.3 that read the token, in the order of that table, and answers
# with the first failure's reason code:
#
#   ticket_header      the header gate (alg, typ, kid, jwk/jku/x5u/x5c, crit),
#                      or a token that is not a compact JWS at all
#   unknown_kid        the `kid` names no key of the issuer's key set
#   signature_invalid  the signature does not verify
#   iss_mismatch, aud_mismatch, env_mismatch
#   expired            exp <= now - leeway
#   not_yet_valid      iat or nbf after now + leeway
#   lifetime_too_long  exp - iat over 600 s
#   claims_invalid     any other claim breaks its rule (section 4.1)
#   issued_before_start  iat before the relay's start plus the leeway
#
# `TicketLedger` then refuses a ticket id seen before (`ticket_reused`) and
# remembers each until its exp plus the leeway; a full ledger refuses
# (`relay_full`) and never forgets early. Unknown claims are ignored.
#
# No refusal carries any byte of the token. No pointer type appears in the
# public surface.
# =============================================================================

from jose import JwsVerifier
from json import (
    JSON_ARRAY,
    JSON_NUMBER,
    JSON_OBJECT,
    JSON_STRING,
    JsonValue,
    parse_int64_text,
    parse_json_bytes,
    refuse_duplicate_keys,
)


comptime TICKET_TYP: String = "komira-relay-ticket+jwt"
# The longest ticket accepted in the connect request, in bytes.
comptime TICKET_MAX_BYTES: Int = 4096
comptime TICKET_MAX_SHARES: Int = 16
# The longest connect-by window, exp - iat, in seconds.
comptime TICKET_MAX_WINDOW_S: Int64 = 600
comptime TICKET_MIN_MAX_AGE_S: Int64 = 60
comptime TICKET_MAX_MAX_AGE_S: Int64 = 28800
comptime RELAY_DEFAULT_LEEWAY_S: Int64 = 30
comptime RELAY_MAX_LEEWAY_S: Int64 = 60
comptime RELAY_DEFAULT_MAX_TICKET_IDS: Int = 100000

comptime _SHARE_MAX_BYTES: Int = 200
comptime _SHARE_MAX_SEGMENTS: Int = 8
comptime _SEGMENT_MAX_BYTES: Int = 64
comptime _APP_MAX_BYTES: Int = 63
comptime _SUB_MAX_BYTES: Int = 256
comptime _JTI_MIN_BYTES: Int = 16
comptime _JTI_MAX_BYTES: Int = 64
comptime _PAYLOAD_MAX_DEPTH: Int = 8


# =============================================================================
# Section 1: the grammars (section 3 of the design).
# =============================================================================
def _is_lower(c: UInt8) -> Bool:
    return c >= UInt8(0x61) and c <= UInt8(0x7A)


def _is_digit(c: UInt8) -> Bool:
    return c >= UInt8(0x30) and c <= UInt8(0x39)


def _is_alpha(c: UInt8) -> Bool:
    return _is_lower(c) or (c >= UInt8(0x41) and c <= UInt8(0x5A))


def _is_segment_byte(c: UInt8) -> Bool:
    # ALPHA / DIGIT / "." / "_" / "~" / "-"
    return (
        _is_alpha(c)
        or _is_digit(c)
        or c == UInt8(0x2E)
        or c == UInt8(0x5F)
        or c == UInt8(0x7E)
        or c == UInt8(0x2D)
    )


def is_app_name(s: String) -> Bool:
    """`[a-z][a-z0-9-]{0,62}`: an app's registered name."""
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > _APP_MAX_BYTES or not _is_lower(b[0]):
        return False
    for i in range(1, len(b)):
        if not (_is_lower(b[i]) or _is_digit(b[i]) or b[i] == UInt8(0x2D)):
            return False
    return True


def share_app(share: String) -> String:
    """The first segment of a share id (its owning app), or the whole string
    when it holds no `/`."""
    var b = share.as_bytes()
    for i in range(len(b)):
        if b[i] == UInt8(0x2F):
            return String(share[byte=0:i])
    return share.copy()


def is_share_id(s: String) -> Bool:
    """`app_name 1*8("/" segment)`, at most 200 bytes, each segment 1 to 64
    bytes of ALPHA, DIGIT, `.`, `_`, `~` and `-`."""
    var b = s.as_bytes()
    if len(b) > _SHARE_MAX_BYTES:
        return False
    var app = share_app(s)
    if not is_app_name(app):
        return False
    var i = len(app.as_bytes())
    var segments = 0
    while i < len(b):
        # b[i] is a "/": the app name ends at the first one.
        var start = i + 1
        var j = start
        while j < len(b) and b[j] != UInt8(0x2F):
            if not _is_segment_byte(b[j]):
                return False
            j += 1
        if j == start or j - start > _SEGMENT_MAX_BYTES:
            return False
        segments += 1
        i = j
    return segments >= 1 and segments <= _SHARE_MAX_SEGMENTS


def is_ticket_id(s: String) -> Bool:
    """A `jti`: 16 to 64 base64url characters."""
    var b = s.as_bytes()
    if len(b) < _JTI_MIN_BYTES or len(b) > _JTI_MAX_BYTES:
        return False
    for i in range(len(b)):
        var c = b[i]
        if not (
            _is_alpha(c) or _is_digit(c) or c == UInt8(0x2D) or c == UInt8(0x5F)
        ):
            return False
    return True


def is_subject(s: String) -> Bool:
    """A `sub`: 1 to 256 printable ASCII bytes (0x21 to 0x7E)."""
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > _SUB_MAX_BYTES:
        return False
    for i in range(len(b)):
        if b[i] < UInt8(0x21) or b[i] > UInt8(0x7E):
            return False
    return True


# =============================================================================
# Section 2: the policy and the checked ticket.
# =============================================================================
struct TicketPolicy(Copyable, Movable):
    """What a ticket (and an app's service token) is checked against: the
    issuer's `iss`, this relay's audience, the environment id, and the clock
    leeway (0 to 60 s, 30 by default)."""

    var issuer: String
    var audience: String
    var environment_id: String
    var leeway_s: Int64

    def __init__(
        out self,
        *,
        issuer: String,
        audience: String,
        environment_id: String,
        leeway_s: Int64 = RELAY_DEFAULT_LEEWAY_S,
    ) raises:
        """Raises `relay: <field> ...` for an empty issuer, audience or
        environment id, or a leeway outside 0 to 60 s."""
        if issuer.byte_length() == 0:
            raise Error("relay: the issuer is empty")
        if audience.byte_length() == 0:
            raise Error("relay: the audience is empty")
        if environment_id.byte_length() == 0:
            raise Error("relay: the environment id is empty")
        if leeway_s < 0 or leeway_s > RELAY_MAX_LEEWAY_S:
            raise Error("relay: the leeway must be 0 to 60 seconds")
        self.issuer = issuer.copy()
        self.audience = audience.copy()
        self.environment_id = environment_id.copy()
        self.leeway_s = leeway_s


@fieldwise_init
struct Ticket(Copyable, Movable):
    """The claims of a ticket that passed every check: who the socket is for,
    the app that asked for it, the shares it subscribes to, how long it may
    stay open, its times and its id."""

    var sub: String
    var app: String
    var shares: List[String]
    var max_age_s: Int64
    var iat: Int64
    var exp: Int64
    var jti: String


@fieldwise_init
struct TicketOutcome(Movable):
    """`code` is `ok` with the ticket, or the reason code of the first check
    that failed (see the file header) with no ticket."""

    var code: String
    var ticket: Optional[Ticket]

    def ok(self) -> Bool:
        return Bool(self.ticket)


def _refused(code: String) -> TicketOutcome:
    return TicketOutcome(code.copy(), Optional[Ticket]())


def _jose_code(message: String) -> String:
    """Map a `jose` refusal to its row of section 4.3. jose names its
    refusals by fixed text only, so the row is chosen by that text: a `kid`
    that selects no key, a signature that fails, and every other refusal,
    which `jose` makes in its header gate before any key work."""
    if message.find("kid names").or_else(-1) >= 0:
        return String("unknown_kid")
    if message.find("signature").or_else(-1) >= 0:
        return String("signature_invalid")
    return String("ticket_header")


def _member(obj: JsonValue, name: String) -> Int:
    for i in range(len(obj.obj_keys)):
        if obj.obj_keys[i] == name:
            return i
    return -1


def _string_member(obj: JsonValue, name: String) -> Optional[String]:
    var at = _member(obj, name)
    if at < 0 or obj.children[at].kind != JSON_STRING:
        return Optional[String]()
    return Optional[String](obj.children[at].text.copy())


def _int_member(obj: JsonValue, name: String) -> Optional[Int64]:
    """A non-negative integer member, or None when absent or not one."""
    var at = _member(obj, name)
    if at < 0:
        return Optional[Int64]()
    ref v = obj.children[at]
    if v.kind != JSON_NUMBER or not v.is_integral_number():
        return Optional[Int64]()
    var b = v.text.as_bytes()
    if b[0] == UInt8(0x2D):
        return Optional[Int64]()
    try:
        return Optional[Int64](parse_int64_text(v.text))
    except:
        return Optional[Int64]()


def _shares_member(obj: JsonValue, app: String) -> Optional[List[String]]:
    """The `shares` array: 0 to 16 share ids under `app`, none twice."""
    var at = _member(obj, "shares")
    if at < 0 or obj.children[at].kind != JSON_ARRAY:
        return Optional[List[String]]()
    ref arr = obj.children[at].children
    if len(arr) > TICKET_MAX_SHARES:
        return Optional[List[String]]()
    var out = List[String]()
    for i in range(len(arr)):
        if arr[i].kind != JSON_STRING:
            return Optional[List[String]]()
        ref s = arr[i].text
        if not is_share_id(s) or share_app(s) != app:
            return Optional[List[String]]()
        for j in range(len(out)):
            if out[j] == s:
                return Optional[List[String]]()
        out.append(s.copy())
    return Optional[List[String]](out^)


def check_ticket(
    token: String,
    verifier: JwsVerifier,
    policy: TicketPolicy,
    now: Int64,
    started_at: Int64,
) -> TicketOutcome:
    """Check `token` as section 4.3 rows 4 to 8 say, at time `now`, for a
    relay that started at `started_at`. The ticket id is not spent here: that
    is `TicketLedger.spend`."""
    var payload: List[UInt8]
    try:
        payload = verifier.verify_with_typ(
            token, Optional[String](TICKET_TYP), True
        ).payload()
    except e:
        return _refused(_jose_code(String(e)))

    var claims: JsonValue
    try:
        claims = parse_json_bytes(payload, _PAYLOAD_MAX_DEPTH)
        refuse_duplicate_keys(claims)
    except:
        return _refused("claims_invalid")
    if claims.kind != JSON_OBJECT:
        return _refused("claims_invalid")

    var iss = _string_member(claims, "iss")
    if not iss or iss.value() != policy.issuer:
        return _refused("iss_mismatch")
    var aud = _string_member(claims, "aud")
    if not aud or aud.value() != policy.audience:
        return _refused("aud_mismatch")
    var env = _string_member(claims, "env")
    if not env or env.value() != policy.environment_id:
        return _refused("env_mismatch")

    var iat = _int_member(claims, "iat")
    var exp = _int_member(claims, "exp")
    if not iat or not exp:
        return _refused("claims_invalid")
    var nbf: Optional[Int64] = Optional[Int64]()
    if _member(claims, "nbf") >= 0:
        nbf = _int_member(claims, "nbf")
        if not nbf:
            return _refused("claims_invalid")
    var leeway = policy.leeway_s
    if exp.value() <= now - leeway:
        return _refused("expired")
    if iat.value() > now + leeway:
        return _refused("not_yet_valid")
    if nbf and nbf.value() > now + leeway:
        return _refused("not_yet_valid")
    var window = exp.value() - iat.value()
    if window <= 0:
        return _refused("claims_invalid")
    if window > TICKET_MAX_WINDOW_S:
        return _refused("lifetime_too_long")

    var sub = _string_member(claims, "sub")
    var app = _string_member(claims, "app")
    var jti = _string_member(claims, "jti")
    var max_age = _int_member(claims, "max_age")
    if not sub or not is_subject(sub.value()):
        return _refused("claims_invalid")
    if not app or not is_app_name(app.value()):
        return _refused("claims_invalid")
    if not jti or not is_ticket_id(jti.value()):
        return _refused("claims_invalid")
    if (
        not max_age
        or max_age.value() < TICKET_MIN_MAX_AGE_S
        or max_age.value() > TICKET_MAX_MAX_AGE_S
    ):
        return _refused("claims_invalid")
    var shares = _shares_member(claims, app.value())
    if not shares:
        return _refused("claims_invalid")

    if iat.value() < started_at + leeway:
        return _refused("issued_before_start")

    return TicketOutcome(
        String("ok"),
        Optional[Ticket](
            Ticket(
                sub.value().copy(),
                app.value().copy(),
                shares.value().copy(),
                max_age.value(),
                iat.value(),
                exp.value(),
                jti.value().copy(),
            )
        ),
    )


# =============================================================================
# Section 3: the ledger of spent ticket ids (section 4.3 row 9, section 7).
# =============================================================================
struct TicketLedger(Movable, Sized):
    """The ticket ids this relay process has admitted, each kept until its
    `exp` plus the leeway, in memory only: after a restart the start window
    and `issued_before_start` refuse every ticket issued before it. At most
    `max_ids` are held; a full ledger refuses rather than forget one early,
    since forgetting early would let a ticket be used twice."""

    var _forget_at: Dict[String, Int64]
    var _max_ids: Int

    def __init__(out self, max_ids: Int = RELAY_DEFAULT_MAX_TICKET_IDS):
        self._forget_at = Dict[String, Int64]()
        self._max_ids = max_ids

    def __len__(self) -> Int:
        return len(self._forget_at)

    def _prune(mut self, now: Int64):
        """Forget every id whose time has passed."""
        var kept = Dict[String, Int64]()
        for item in self._forget_at.items():
            if item.value >= now:
                kept[item.key.copy()] = item.value
        self._forget_at = kept^

    def spend(mut self, jti: String, forget_at: Int64, now: Int64) -> String:
        """Record `jti` as used until `forget_at`. Returns `ok`, or
        `ticket_reused` when it is already recorded and not yet forgotten, or
        `relay_full` when the ledger holds `max_ids` live ids."""
        var seen = self._forget_at.get(jti)
        if seen and seen.value() >= now:
            return String("ticket_reused")
        if len(self._forget_at) >= self._max_ids:
            self._prune(now)
            if len(self._forget_at) >= self._max_ids:
                return String("relay_full")
        self._forget_at[jti.copy()] = forget_at
        return String("ok")
