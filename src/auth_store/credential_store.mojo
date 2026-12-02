# =============================================================================
# auth_store/credential_store.mojo -- password credentials on any db
#   `Database`.
# =============================================================================
#
# `CredentialStore[DB]` owns one `Database` and uses only its structured
# operations. A credential is one row per user: the email the user signs in
# with, matched exactly as stored (no normalization), and the `password`
# package's stored hash. The plaintext is hashed on the way in and never
# stored, logged or returned. Ids and times come from the caller; the only
# randomness is the salt `PasswordHash.create` draws.
#
# SIGN-IN. `authenticate` answers the user id for a matching email and
# password, and None otherwise. It always verifies the password against one
# hash (`sign_in_hash`): the stored one, or, when no credential has the
# email, `PasswordHash.dummy()`, a well-formed value at the production
# iteration count that no password matches. So an unknown email gets the
# same answer as a wrong password, for the same full PBKDF2 derivation, and
# neither the answer nor its timing says which emails have accounts. Two
# inputs answer None without deriving anything, whatever the email: a
# password over the `password` package's byte limit, and a stored hash that
# does not parse (a corrupt row), which never raises. A user with no
# credential row, such as a machine principal, can never sign in with a
# password.
#
# The store checks no password policy: the caller checks a new password
# before `create_credential` or `set_password`.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import Database, DbColVal, DbValue, Filter, Pred, Uuid
from password import PasswordHash

from auth_store.errors import ERR_CREDENTIAL_EMAIL_TAKEN, ERR_CREDENTIAL_EXISTS
from auth_store.rows import UserCredential, credential_from_row, credential_to_row
from auth_store.schema import CREDENTIALS, credential_cols


def sign_in_hash(found: Optional[UserCredential]) -> PasswordHash:
    """The hash a sign-in verifies the presented password against: the
    credential's own, or `PasswordHash.dummy()` (a full-cost value no
    password matches) when there is no credential. Every sign-in verifies
    against one of the two, so an unknown email costs a full verify."""
    if found:
        return PasswordHash.from_encoded(String(found.value().password_hash))
    return PasswordHash.dummy()


struct CredentialStore[DB: Database](Movable):
    """Password credentials over one `Database` (see the module header). Owns
    the database by value."""

    var _db: Self.DB

    def __init__(out self, var db: Self.DB):
        self._db = db^

    def database(ref self) -> ref [self._db] Self.DB:
        """Borrow the database, to run several calls in one transaction."""
        return self._db

    def into_database(deinit self) -> Self.DB:
        """Hand the database back."""
        return self._db^

    def create_credential[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        user_id: Uuid,
        email: String,
        password: String,
        now_us: Int64,
    ) raises -> UserCredential:
        """Store a credential for `user_id`: `email` as given and a fresh hash
        of `password`. Raises ERR_CREDENTIAL_EMAIL_TAKEN when a credential
        has `email` exactly, and ERR_CREDENTIAL_EXISTS when `user_id` has
        one; in both cases nothing is written. A password the `password`
        package refuses to hash (longer than its byte limit) raises before
        anything is written. A credential with the same email inserted by
        another connection after the check is refused by the column's
        `UNIQUE` constraint, and the backend's error is raised."""
        if self.get_by_email[RT](reactor, email):
            raise Error(String(ERR_CREDENTIAL_EMAIL_TAKEN))
        var credential = UserCredential(
            user_id=user_id,
            email=String(email),
            password_hash=PasswordHash.create(password).as_str(),
            created_at=now_us,
            updated_at=now_us,
        )
        var won = self._db.create_if_absent[RT](
            reactor,
            String(CREDENTIALS),
            String("user_id"),
            DbValue.uuid(user_id.bytes()),
            credential_cols(),
            credential_to_row(credential),
        )
        if not won:
            raise Error(String(ERR_CREDENTIAL_EXISTS))
        return credential^

    def get[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], user_id: Uuid) raises -> Optional[UserCredential]:
        """The credential of `user_id`; None when the user has none."""
        var got = self._db.get_by_key[RT](
            reactor,
            String(CREDENTIALS),
            credential_cols(),
            String("user_id"),
            DbValue.uuid(user_id.bytes()),
        )
        if not got:
            return Optional[UserCredential]()
        return Optional[UserCredential](credential_from_row(got.take()))

    def get_by_email[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], email: String) raises -> Optional[UserCredential]:
        """The credential whose email is exactly `email` (no normalization),
        with no password check: for the sign-up duplicate check and for an
        operator's lookup, never as a sign-in."""
        var got = self._db.get_by_key[RT](
            reactor,
            String(CREDENTIALS),
            credential_cols(),
            String("email"),
            DbValue.text(String(email)),
        )
        if not got:
            return Optional[UserCredential]()
        return Optional[UserCredential](credential_from_row(got.take()))

    def authenticate[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], email: String, password: String) raises -> Optional[Uuid]:
        """The user id when a credential has `email` exactly and `password`
        verifies against its hash; None for an unknown email, a wrong
        password, or a stored hash that does not parse. An unknown email is
        verified against the dummy hash, at the cost of a wrong password
        (see `sign_in_hash` and the module header)."""
        var found = self.get_by_email[RT](reactor, email)
        var matched = sign_in_hash(found).verify(password)
        if not matched or not found:
            return Optional[Uuid]()
        return Optional[Uuid](found.value().user_id)

    def set_password[
        RT: Runtime
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        user_id: Uuid,
        password: String,
        now_us: Int64,
    ) raises -> Bool:
        """Replace the stored hash of `user_id` with a fresh hash of
        `password` (a new salt) and stamp `updated_at`; the email and
        `created_at` are kept. False, and nothing written, when the user has
        no credential. The caller has verified the current password, and
        revokes the user's sessions after (`SessionStore.revoke_all_for_user`)."""
        var updates = List[DbColVal]()
        updates.append(DbColVal.bind(String("password_hash"), DbValue.text(PasswordHash.create(password).as_str())))
        updates.append(DbColVal.bind(String("updated_at"), DbValue.int8(now_us)))
        var n = self._db.conditional_update[RT](
            reactor,
            String(CREDENTIALS),
            Filter.just(Pred.eq(String("user_id"), DbValue.uuid(user_id.bytes()))),
            updates^,
            False,
            Optional[String](),
            List[String](),
        )
        return n > 0
