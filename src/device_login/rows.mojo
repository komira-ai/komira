# =============================================================================
# device_login/rows.mojo -- a device's login request and its refresh tokens,
#   as stored, and the lifetimes that bound them.
# =============================================================================
#
# A request holds the SHA-256 (login_tokens.hash_token) of its device code and
# of its user code, never a code. Its status is DEVICE_PENDING until an
# approve moves it to DEVICE_AUTHORIZED or a deny to DEVICE_DENIED; neither
# leaves again. The times are microseconds since the epoch, given by the
# caller:
#
#   created_at         the authorize
#   expires_at         created_at + DEVICE_CODE_TTL_US; from then on the codes
#                      answer nothing, whatever the status
#   last_polled_at     the last poll of a pending request (the authorize at
#                      first), the base of the polling interval
#   decided_at         the approve or deny, 0 before; a refresh family ends
#                      REFRESH_FAMILY_TTL_US after the approve
#   redeemed_at        the poll that collected the tokens, 0 before; a request
#                      is redeemed once
#   family_revoked_at  when a used refresh token came back, 0 before; the
#                      family then refreshes nothing
#
# Every flag a guard reads is one of these integers (0 for not yet), never a
# boolean. The two public keys are opaque: stored as given ("" when none) and
# handed back unchanged; this package never reads them. The approver is the
# user who approved, empty until then.
#
# A refresh token row holds the SHA-256 of one refresh token, the device it
# belongs to, and `used_at`, 0 until the token is exchanged. Every refresh
# token a device was ever given has a row: the rows of one device are its
# family.
#
# A stored status this package does not know raises ERR_UNKNOWN_STATUS on
# read; it is never read as one it knows.
# =============================================================================

from db import DbRow, DbValue, LOGICAL_UUID, Uuid

from device_login.errors import ERR_UNKNOWN_STATUS

# The request statuses, as stored.
comptime DEVICE_PENDING: Int = 0
comptime DEVICE_AUTHORIZED: Int = 1
comptime DEVICE_DENIED: Int = 2

comptime _US_PER_S: Int64 = 1_000_000

# How long the device code and the user code last: 300 seconds.
comptime DEVICE_CODE_TTL_S: Int64 = 300
comptime DEVICE_CODE_TTL_US: Int64 = DEVICE_CODE_TTL_S * _US_PER_S
# The polling interval a device is told: 5 seconds. A pending request polled
# again sooner answers slow_down.
comptime POLL_INTERVAL_S: Int64 = 5
comptime POLL_INTERVAL_US: Int64 = POLL_INTERVAL_S * _US_PER_S
# How long an access token lasts, as the session it becomes: 1 hour.
comptime ACCESS_TOKEN_TTL_S: Int64 = 3600
comptime ACCESS_TOKEN_TTL_US: Int64 = ACCESS_TOKEN_TTL_S * _US_PER_S
# How long a refresh family lasts after the approve: 14 days, the session
# lifetime.
comptime REFRESH_FAMILY_TTL_US: Int64 = 14 * 86400 * _US_PER_S


def check_status(status: Int) raises:
    """Raise ERR_UNKNOWN_STATUS followed by `status` unless it is a DEVICE_*
    status."""
    if status != DEVICE_PENDING and status != DEVICE_AUTHORIZED and status != DEVICE_DENIED:
        raise Error(String(ERR_UNKNOWN_STATUS) + String(status))


@fieldwise_init
struct DeviceRequest(Copyable, Movable):
    """One device's login request (see the file header)."""

    var device_id: Uuid
    var device_code_hash: String
    var user_code_hash: String
    var status: Int
    var device_label: String
    var device_public_key: String
    var approver_public_key: String
    var approver_user_id: Optional[Uuid]
    var created_at: Int64
    var expires_at: Int64
    var last_polled_at: Int64
    var decided_at: Int64
    var redeemed_at: Int64
    var family_revoked_at: Int64

    def is_expired(self, now_us: Int64) -> Bool:
        """True from `expires_at` on."""
        return now_us >= self.expires_at

    def is_pending(self) -> Bool:
        return self.status == DEVICE_PENDING

    def is_authorized(self) -> Bool:
        return self.status == DEVICE_AUTHORIZED

    def is_denied(self) -> Bool:
        return self.status == DEVICE_DENIED

    def is_redeemed(self) -> Bool:
        return self.redeemed_at != 0

    def status_name(self) -> String:
        """`pending`, `authorized` or `denied`: the status an approve or a
        deny replies with."""
        if self.status == DEVICE_AUTHORIZED:
            return String("authorized")
        if self.status == DEVICE_DENIED:
            return String("denied")
        return String("pending")

    def family_ends_at(self) -> Int64:
        """When the refresh family of an authorized request ends: the approve
        plus REFRESH_FAMILY_TTL_US."""
        return self.decided_at + REFRESH_FAMILY_TTL_US


@fieldwise_init
struct RefreshTokenRow(Copyable, Movable):
    """One refresh token of a device's family, kept as its hash."""

    var token_hash: String
    var device_id: Uuid
    var created_at: Int64
    var used_at: Int64


def _uuid(id: Uuid) -> DbValue:
    return DbValue.uuid(id.bytes())


def _i64(v: Int64) -> DbValue:
    return DbValue.int8(v)


def request_to_row(r: DeviceRequest) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(_uuid(r.device_id))
    out.append(DbValue.text(String(r.device_code_hash)))
    out.append(DbValue.text(String(r.user_code_hash)))
    out.append(_i64(Int64(r.status)))
    out.append(DbValue.text(String(r.device_label)))
    out.append(DbValue.text(String(r.device_public_key)))
    out.append(DbValue.text(String(r.approver_public_key)))
    if r.approver_user_id:
        out.append(_uuid(r.approver_user_id.value()))
    else:
        out.append(DbValue.null(LOGICAL_UUID))
    out.append(_i64(r.created_at))
    out.append(_i64(r.expires_at))
    out.append(_i64(r.last_polled_at))
    out.append(_i64(r.decided_at))
    out.append(_i64(r.redeemed_at))
    out.append(_i64(r.family_revoked_at))
    return out^


def request_from_row(r: DbRow) raises -> DeviceRequest:
    var status = Int(r.get_int8(3))
    check_status(status)
    var approver = Optional[Uuid]()
    if not r.is_null(7):
        approver = Optional[Uuid](Uuid(r.get_uuid(7)))
    return DeviceRequest(
        device_id=Uuid(r.get_uuid(0)),
        device_code_hash=r.get_text(1),
        user_code_hash=r.get_text(2),
        status=status,
        device_label=r.get_text(4),
        device_public_key=r.get_text(5),
        approver_public_key=r.get_text(6),
        approver_user_id=approver^,
        created_at=r.get_int8(8),
        expires_at=r.get_int8(9),
        last_polled_at=r.get_int8(10),
        decided_at=r.get_int8(11),
        redeemed_at=r.get_int8(12),
        family_revoked_at=r.get_int8(13),
    )


def refresh_to_row(t: RefreshTokenRow) -> List[DbValue]:
    var out = List[DbValue]()
    out.append(DbValue.text(String(t.token_hash)))
    out.append(_uuid(t.device_id))
    out.append(_i64(t.created_at))
    out.append(_i64(t.used_at))
    return out^


def refresh_from_row(r: DbRow) raises -> RefreshTokenRow:
    return RefreshTokenRow(
        token_hash=r.get_text(0),
        device_id=Uuid(r.get_uuid(1)),
        created_at=r.get_int8(2),
        used_at=r.get_int8(3),
    )
