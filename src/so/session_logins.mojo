"""`SessionLogins`: the database login source of one session.

The session registers the `komira.postgres.table`, `komira.postgres.query`,
`komira.mysql.table` and `komira.mysql.query` scan kinds when it starts,
before any credential is defined, so the handle it gives them reads the
session's credentials as they are when a scan connects: a name sealed later,
or sealed again with a new value, is what the next scan uses. It shares the session's secret store and its table of sealed kinds and
holds no value of its own.

`login(credential, location)` resolves the user (`KOMIRA_FIELD_USER`) and the
password (`KOMIRA_FIELD_PASSWORD`) of a `Password` credential. The password
stays a zeroizing `SecretValue`; the resolver reveals it only to the login
exchange. The store answers from memory, so the reactor `login` passes it
(`session_reactor`) is left untouched. A refusal names the credential and the
location, never a value.
"""

from db_source import DbLogin, DbLoginSource
from sdk_exec.engine_context import EngineRuntime
from secret_store import SecretValue

from .credential_store import SessionSecretStore
from .credentials import (
    CREDENTIAL_UNBOUND,
    SealedKinds,
    SessionCredentials,
    _secret_ref,
    kind_label,
)
from .session_reactor import session_reactor
from .status import KOMIRA_CRED_PASSWORD, KOMIRA_FIELD_PASSWORD, KOMIRA_FIELD_USER


struct SessionLogins(DbLoginSource):
    """A handle on one session's sealed `Password` credentials."""

    var _store: SessionSecretStore
    var _kinds: SealedKinds

    def __init__(out self, credentials: SessionCredentials):
        """A handle over `credentials`' store and sealed kinds."""
        self._store = credentials.secret_store()
        self._kinds = credentials.sealed_kinds()

    def __init__(out self, *, copy: Self):
        """A second handle over the same store and kinds."""
        self._store = copy._store.share()
        self._kinds = copy._kinds.copy()

    def login(self, credential: String, location: String) raises -> DbLogin:
        """The user and password sealed under `credential`.

        Raises:
            `CREDENTIAL_UNBOUND` when nothing is sealed under `credential`;
            `CREDENTIAL_KIND_MISMATCH` when the value sealed under it is not a
            `Password`.
        """
        var kind = self._kinds.kind_of(credential)
        if kind == Int32(0):
            raise Error(
                String(CREDENTIAL_UNBOUND)
                + ": credential="
                + credential
                + " has no sealed value on this session"
            )
        if kind != KOMIRA_CRED_PASSWORD:
            raise Error(
                String("CREDENTIAL_KIND_MISMATCH: credential=")
                + credential
                + ": "
                + location
                + " logs in with a Password, and the value sealed under the"
                + " name is of kind "
                + kind_label(kind)
            )
        var store = self._store.share()
        var reactor = session_reactor()
        var user = store.resolve[EngineRuntime](
            _secret_ref(credential, KOMIRA_FIELD_USER), reactor
        )
        var password = store.resolve[EngineRuntime](
            _secret_ref(credential, KOMIRA_FIELD_PASSWORD), reactor
        )
        return DbLogin(String(StringSlice(from_utf8=user.revealed_bytes())), password^)

