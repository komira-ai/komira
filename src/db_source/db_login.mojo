# =============================================================================
# db_login — where a database scan gets the user and password of its
# credential.
# =============================================================================
#
# The plan names a credential and never holds its value. The engine that
# executes the plan gives the resolver a `DbLoginSource`: a handle on whatever
# holds the sealed values (`libkomira`'s session, or a test's fixed table). The
# resolver asks it for the login of a credential name when it connects and for
# nothing else, and reveals the password only to the authentication exchange.
# =============================================================================

from secret_store import SecretValue


struct DbLogin(Movable):
    """The user name and the password of one database credential. The
    password is a `SecretValue`: it is wiped when the login is dropped, and
    its text never appears in a message."""

    var user: String
    var password: SecretValue

    def __init__(out self, var user: String, var password: SecretValue):
        self.user = user^
        self.password = password^


trait DbLoginSource(Copyable, Movable, Deinitable):
    """What a database resolver asks for the login behind a credential name."""

    def login(
        self, credential: String, location: String
    ) raises -> DbLogin:
        """The login sealed under `credential`, for a connection to
        `location` (`postgres://<host>:<port>/<database>` or
        `mysql://<host>:<port>/<database>`, plus ` table=<table>` for a table
        scan).

        Raises:
            Whatever the source refuses with: no value sealed under the name
            (`CREDENTIAL_UNBOUND`), or a value of another kind
            (`CREDENTIAL_KIND_MISMATCH`). The message holds no secret.
        """
        ...
