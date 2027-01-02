# =============================================================================
# auth_store/api_key_store.mojo -- API keys on any db `Database`.
# =============================================================================
#
# `ApiKeyStore[DB]` owns one `Database` and uses only its structured
# operations. Ids, times and lifetimes come from the caller and a key's 32
# bytes from the caller's `TokenEntropy`: the store reads no clock.
#
#   mint     a new key (`login_tokens.ApiKeyToken`, `ak_` and 64 lowercase hex
#            characters) for a principal, with its constraints, a label and
#            a lifetime. The row keeps the SHA-256 of the whole key, its
#            display prefix (`ak_` and the first 8 hex characters) and the
#            label; the key itself is returned this once. Refused before
#            anything is drawn or written: a lifetime of 0 or less or over
#            API_KEY_MAX_LIFETIME_US (90 days, for a person's key and a
#            machine's alike), a mask that is not `mask_is_valid`, and a
#            scope that is the nil UUID
#   resolve  hash the presented key and look it up. Unknown, revoked, or
#            `now >= expires_at` is None (one answer: a bare 401). A live key
#            is its `ApiKeyInfo`, whose principal and constraints go to
#            `key_decision` on each call
#   get      a key by id, for the revoke route's check that it is the
#            caller's to revoke
#   list_keys
#            an organization's keys (or those of one scope in it), revoked
#            ones included, in id order
#   revoke   by id: `revoked := 1` and the version moved by one, guarded on
#            `revoked = 0`; an unknown or already revoked id is a silent
#            success that writes nothing, so the secret is never needed again
#
# No read projects the hash column: `get`, `list_keys` and `resolve` answer
# `ApiKeyInfo`, which has no field for it, so no listing can show it.
#
# Revoking every session of a user (`SessionStore.revoke_all_for_user`, on a
# password change or account deletion) writes only the session table and
# never an API key: a key is a separate credential, and a script that uses
# one keeps working. Removing the principal's membership is what ends what a
# key can do, at its next call (authority.mojo).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Order, Pred, Uuid
from login_tokens import API_KEY_PREFIX, ApiKeyToken, TokenEntropy, hash_token

from auth_store.constraints import KeyConstraints, mask_is_valid
from auth_store.errors import ERR_API_KEY_LIFETIME, ERR_API_KEY_MASK, ERR_API_KEY_NIL_SCOPE
from auth_store.rows import ApiKeyInfo, api_key_info_from_row, api_key_to_row
from auth_store.schema import API_KEYS, api_key_cols, api_key_info_cols

# The longest an API key may live: 90 days, the same for a person's key and a
# machine's. A machine key is the more valuable credential, and the answer to
# its rotation is automation, not a longer life.
comptime API_KEY_MAX_LIFETIME_US: Int64 = 90 * 24 * 3600 * 1_000_000

# How many hex characters of the key's body its display prefix shows after
# `ak_`: enough to tell keys apart in a list, far too few to use one.
comptime API_KEY_DISPLAY_HEX: Int = 8


def lifetime_is_valid(lifetime_us: Int64) -> Bool:
    """True for a lifetime above 0 and at most API_KEY_MAX_LIFETIME_US: no key
    may be unbounded."""
    return lifetime_us > Int64(0) and lifetime_us <= API_KEY_MAX_LIFETIME_US


def api_key_display_prefix(key: String) -> String:
    """The first `len(API_KEY_PREFIX) + API_KEY_DISPLAY_HEX` bytes of `key`
    (`ak_` and 8 hex characters for a key `mint` made), or all of a shorter
    one. It is what a list shows, and it is not enough to use the key."""
    var bytes = key.as_bytes()
    var take = String(API_KEY_PREFIX).byte_length() + API_KEY_DISPLAY_HEX
    if take > len(bytes):
        take = len(bytes)
    var out = String()
    for i in range(take):
        out += chr(Int(bytes[i]))
    return out^


def _id_is(id: Uuid) -> Pred:
    return Pred.eq(String("id"), DbValue.uuid(id.bytes()))


struct ApiKeyStore[DB: Database](Movable):
    """API keys over one `Database` (see the module header). Owns the
    database by value."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database, to run several calls in one transaction."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    def mint[
        RT: Runtime, E: TokenEntropy
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        mut entropy: E,
        id: Uuid,
        user_id: Uuid,
        constraints: KeyConstraints,
        label: String,
        now_us: Int64,
        lifetime_us: Int64,
    ) raises -> ApiKeyToken:
        """Mint key `id` naming principal `user_id`, narrowed by
        `constraints`, labelled `label`, live from `now_us` until
        `now_us + lifetime_us`, at version 1. The row keeps the key's hash;
        the returned token is the only copy of the key.

        Raises ERR_API_KEY_LIFETIME unless `lifetime_is_valid(lifetime_us)`,
        ERR_API_KEY_MASK unless `mask_is_valid(constraints.capability_mask)`,
        and ERR_API_KEY_NIL_SCOPE for a scope that is the nil UUID (which is
        how an empty scope is stored); each before anything is drawn or
        written. A failed draw raises before anything is written; an `id`
        that exists is refused by the database, and the stored key is
        unchanged. Whether `user_id` names a principal, and whether the
        caller may mint for it, are the caller's to check."""
        if not lifetime_is_valid(lifetime_us):
            raise Error(String(ERR_API_KEY_LIFETIME))
        if not mask_is_valid(constraints.capability_mask):
            raise Error(String(ERR_API_KEY_MASK))
        if constraints.scope and constraints.scope.value() == Uuid():
            raise Error(String(ERR_API_KEY_NIL_SCOPE))
        var token = ApiKeyToken.generate(entropy)
        var info = ApiKeyInfo(
            id=id,
            user_id=user_id,
            constraints=constraints.copy(),
            prefix=api_key_display_prefix(token.as_str()),
            label=String(label),
            created_at=now_us,
            expires_at=now_us + lifetime_us,
            revoked=False,
            version=Int64(1),
        )
        _ = self._db.put[RT](reactor, String(API_KEYS), api_key_cols(), api_key_to_row(info, token.hashed()))
        return token^

    def resolve[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], bearer: String, now_us: Int64) raises -> Optional[ApiKeyInfo]:
        """The live key `bearer` is at `now_us`, or None when it is unknown,
        revoked, or expired (`now_us >= expires_at`): the three get one
        answer. The bearer is hashed before the lookup and never compared as
        plaintext."""
        var got = self._db.get_by_key[RT](
            reactor,
            String(API_KEYS),
            api_key_info_cols(),
            String("key_hash"),
            DbValue.text(hash_token(bearer)),
        )
        if not got:
            return Optional[ApiKeyInfo]()
        var key = api_key_info_from_row(got.take())
        if key.revoked or now_us >= key.expires_at:
            return Optional[ApiKeyInfo]()
        return Optional[ApiKeyInfo](key^)

    def get[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], id: Uuid) raises -> Optional[ApiKeyInfo]:
        """The key with id `id`, revoked or expired or not; None when there is
        none."""
        var got = self._db.get_by_key[RT](
            reactor, String(API_KEYS), api_key_info_cols(), String("id"), DbValue.uuid(id.bytes())
        )
        if not got:
            return Optional[ApiKeyInfo]()
        return Optional[ApiKeyInfo](api_key_info_from_row(got.take()))

    def list_keys[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], org: Uuid, scope: Optional[Uuid]) raises -> List[ApiKeyInfo]:
        """The keys of `org`, or with `scope` only those of `org` narrowed to
        that scope, revoked and expired ones included, in id order (time order
        for UUIDv7 ids). Each shows its prefix and label, never its hash."""
        var preds = List[Pred]()
        preds.append(Pred.eq(String("org"), DbValue.uuid(org.bytes())))
        if scope:
            preds.append(Pred.eq(String("scope"), DbValue.uuid(scope.value().bytes())))
        var order = List[Order]()
        order.append(Order.asc(String("id")))
        var rows = self._db.query_rows[RT](
            reactor,
            String(API_KEYS),
            api_key_info_cols(),
            Filter.all_of(preds^),
            order^,
            Optional[UInt32](),
        )
        var out = List[ApiKeyInfo]()
        for i in range(rows.__len__()):
            out.append(api_key_info_from_row(rows.row(i)))
        return out^

    def revoke[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], id: Uuid) raises:
        """Revoke the live key `id` and move its version by one. An unknown or
        already revoked id is a silent success and writes nothing."""
        var preds = List[Pred]()
        preds.append(_id_is(id))
        preds.append(Pred.eq(String("revoked"), DbValue.int8(Int64(0))))
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("revoked"), DbValue.int8(Int64(1))))
        _ = self._db.conditional_update[RT](
            reactor,
            String(API_KEYS),
            Filter.all_of(preds^),
            updates^,
            False,
            Optional[String](String("version")),
            List[String](),
        )
