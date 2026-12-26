# =============================================================================
# directory/role.mojo -- the role a member holds in an organization.
# =============================================================================
#
# Three roles, ordered by privilege, so `at_least` answers "this role or a
# more privileged one":
#
#   viewer    (0)
#   developer (1)
#   admin     (2)
#
# The ordinal is what a membership row stores. A stored ordinal this code does
# not know is a data error and raises: coercing it to some role would allow or
# refuse on a guess. The same holds for a role name read from a request.
# =============================================================================

from directory.errors import ERR_UNKNOWN_ROLE, ERR_UNKNOWN_ROLE_NAME

comptime ROLE_VIEWER: Int = 0
comptime ROLE_DEVELOPER: Int = 1
comptime ROLE_ADMIN: Int = 2


struct Role(ImplicitlyCopyable, Movable, Writable):
    """A member's role. Build one with `viewer()`, `developer()` or
    `admin()`, or decode it with `from_int` (a stored ordinal) or `from_str`
    (a name); both raise on a value they do not know."""

    var _value: Int

    def __init__(out self, *, ordinal: Int) raises:
        """The role whose ordinal is `ordinal`; raises `ERR_UNKNOWN_ROLE`
        followed by the ordinal for any other value."""
        if ordinal != ROLE_VIEWER and ordinal != ROLE_DEVELOPER and ordinal != ROLE_ADMIN:
            raise Error(String(ERR_UNKNOWN_ROLE) + String(ordinal))
        self._value = ordinal

    @staticmethod
    def viewer() -> Role:
        return Role(_known=ROLE_VIEWER)

    @staticmethod
    def developer() -> Role:
        return Role(_known=ROLE_DEVELOPER)

    @staticmethod
    def admin() -> Role:
        return Role(_known=ROLE_ADMIN)

    def __init__(out self, *, _known: Int):
        """A role from an ordinal the caller knows is valid."""
        self._value = _known

    @staticmethod
    def from_int(ordinal: Int) raises -> Role:
        """Decode a stored ordinal."""
        return Role(ordinal=ordinal)

    @staticmethod
    def from_str(name: String) raises -> Role:
        """Decode `viewer`, `developer` or `admin`, exactly as written; raises
        `ERR_UNKNOWN_ROLE_NAME` followed by the name for anything else."""
        if name == "viewer":
            return Role.viewer()
        if name == "developer":
            return Role.developer()
        if name == "admin":
            return Role.admin()
        raise Error(String(ERR_UNKNOWN_ROLE_NAME) + name)

    def to_int(self) -> Int:
        """The ordinal a membership row stores."""
        return self._value

    def name(self) -> String:
        """`viewer`, `developer` or `admin`."""
        if self._value == ROLE_ADMIN:
            return String("admin")
        if self._value == ROLE_DEVELOPER:
            return String("developer")
        return String("viewer")

    def is_admin(self) -> Bool:
        return self._value == ROLE_ADMIN

    def at_least(self, other: Role) -> Bool:
        """True when `self` is `other` or more privileged."""
        return self._value >= other._value

    def __eq__(self, other: Role) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Role) -> Bool:
        return self._value != other._value

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())
