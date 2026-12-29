# =============================================================================
# directory/principal.mojo -- what kind of principal a user row is, and the
#   placeholder email of a machine principal.
# =============================================================================
#
# Every principal is a user row, so the memberships that give a person access
# give a machine access the same way, and a principal that has no membership
# gets nothing. A row's kind says what it is:
#
#   human    (0)  a person; `create_user` makes one
#   agent    (1)  a program acting on its own
#   service  (2)  a deployed service
#
# A machine principal (agent or service) has no password credential, so it can
# never sign in with a password: its only credential is an API key. Its email
# is a placeholder no mail reaches, `svc.<slug>@<org>.system.invalid` (the
# `.invalid` top-level name never resolves, RFC 2606), with the organization's
# id in hyphenated form, so it can neither receive mail nor a reset link, and
# it is unique per slug and organization.
#
# A stored kind this code does not know raises on read; it is never coerced to
# one it knows.
# =============================================================================

from db import Uuid

from directory.errors import ERR_PRINCIPAL_KIND, ERR_PRINCIPAL_SLUG, ERR_UNKNOWN_PRINCIPAL_KIND

# The principal kinds, as stored.
comptime PRINCIPAL_HUMAN: Int = 0
comptime PRINCIPAL_AGENT: Int = 1
comptime PRINCIPAL_SERVICE: Int = 2

# The domain under which every machine principal's placeholder email sits.
comptime PRINCIPAL_EMAIL_DOMAIN: StaticString = ".system.invalid"


def check_principal_kind(kind: Int) raises:
    """Raise `ERR_UNKNOWN_PRINCIPAL_KIND` followed by `kind` unless it is a
    PRINCIPAL_*."""
    if kind != PRINCIPAL_HUMAN and kind != PRINCIPAL_AGENT and kind != PRINCIPAL_SERVICE:
        raise Error(String(ERR_UNKNOWN_PRINCIPAL_KIND) + String(kind))


def _slug_byte_ok(b: UInt8) -> Bool:
    return (b >= UInt8(ord("a")) and b <= UInt8(ord("z"))) or (
        b >= UInt8(ord("0")) and b <= UInt8(ord("9"))
    ) or b == UInt8(ord("-"))


def principal_email(kind: Int, slug: String, org: Uuid) raises -> String:
    """The placeholder email of a machine principal named `slug` in `org`:
    `svc.<slug>@<org, hyphenated>.system.invalid`. Raises
    `ERR_PRINCIPAL_KIND` followed by `kind` unless `kind` is
    PRINCIPAL_AGENT or PRINCIPAL_SERVICE, and `ERR_PRINCIPAL_SLUG` unless
    `slug` is one or more of `a`-`z`, `0`-`9` and `-`, so the address has one
    `@` and its local part cannot be read as another principal's."""
    if kind != PRINCIPAL_AGENT and kind != PRINCIPAL_SERVICE:
        raise Error(String(ERR_PRINCIPAL_KIND) + String(kind))
    var bytes = slug.as_bytes()
    if len(bytes) == 0:
        raise Error(String(ERR_PRINCIPAL_SLUG))
    for i in range(len(bytes)):
        if not _slug_byte_ok(bytes[i]):
            raise Error(String(ERR_PRINCIPAL_SLUG))
    return "svc." + slug + "@" + org.to_hyphenated() + String(PRINCIPAL_EMAIL_DOMAIN)
