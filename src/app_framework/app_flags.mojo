# =============================================================================
# app_framework/app_flags.mojo: an app's command line: the library's own
#   flags, the four environment settings among them, and the settings the
#   app declares.
# =============================================================================
#
# One spelling: `--name=value`, the name in lowercase with `-`. Only `--help`
# and `--version` take no value. Refused at start, each with one line that
# names the flag (never the value) and exit status 2:
#
#   * a bare word (named by its position: it may be a value typed without
#     its flag);
#   * any other flag without `=` (a boolean too), and `--help=` or
#     `--version=` with a value;
#   * an empty value;
#   * an unknown flag (`--database_url` with an underscore is unknown);
#   * a flag given twice;
#   * a value that is not of its type (`settings.mojo`);
#   * a missing required flag. The four environment settings are always
#     required: an app without one does not start.
#
# The library's own flags:
#
#   --issuer-url=URL         the login service's issuer, exactly the `iss` of
#                            its identity tokens; https, no path
#   --registry-url=URL       the registry's base URL; https, may have a path
#   --notifications-url=URL  the notification service's base URL
#   --relay-url=URL          the relay's base URL
#   --app-id=UUID            the app's id; optional here, required by
#                            everything that verifies or presents a token
#   --credential-key-ref=REF the secret_ref of the app credential's private
#                            key; optional here, required by
#                            `credential_key`
#   --help                   print every flag and exit 0
#   --version                print the app's version and exit 0
#
# `--help` anywhere on the line wins over everything else, then `--version`:
# a person asking for help gets it even with a broken line.
#
# Nothing here reads an environment variable or a file: a value reaches the
# app only on its command line.
#
# `AppFlags.parse` never raises and never exits. It returns an `AppStart`
# that says whether to run, and if not, what to print where and the exit
# status; the app's `main` prints and exits, so the decision is testable in
# the process.
#
# ENCAPSULATION: `String`, `List[String]`, `Uuid`, `Bool`, `Int` and `Int64`
# in and out. No pointer crosses this file's API.
# =============================================================================

from uuid import Uuid
from uuid.uuid import from_hyphenated

from app_framework.settings import (
    SettingDeclaration,
    SettingType,
    _is_lower_alnum,
    check_environment_url,
    check_setting_value,
    flag_of,
    is_setting_name,
    parse_setting_boolean,
    parse_setting_duration_s,
    parse_setting_integer,
)


comptime FLAG_ISSUER_URL: String = "--issuer-url"
comptime FLAG_REGISTRY_URL: String = "--registry-url"
comptime FLAG_NOTIFICATIONS_URL: String = "--notifications-url"
comptime FLAG_RELAY_URL: String = "--relay-url"
comptime FLAG_APP_ID: String = "--app-id"
comptime FLAG_CREDENTIAL_KEY_REF: String = "--credential-key-ref"
comptime FLAG_HELP: String = "--help"
comptime FLAG_VERSION: String = "--version"

# The exit status of a refused command line.
comptime EXIT_REFUSED: Int = 2

comptime _RUN: Int = 0
comptime _HELP: Int = 1
comptime _VERSION: Int = 2
comptime _REFUSED: Int = 3


def reserved_setting_names() -> List[String]:
    """The names a declared setting may not take: the library's flags, and
    the `http_auth` flags the library sets itself."""
    var out = List[String]()
    out.append(String("accept_typ"))
    out.append(String("app_id"))
    out.append(String("audience"))
    out.append(String("copy_claim"))
    out.append(String("credential_key_ref"))
    out.append(String("help"))
    out.append(String("issuer"))
    out.append(String("issuer_url"))
    out.append(String("jwks_alg"))
    out.append(String("jwks_max_stale"))
    out.append(String("jwks_url"))
    out.append(String("leeway_s"))
    out.append(String("max_ttl"))
    out.append(String("notifications_url"))
    out.append(String("registry_url"))
    out.append(String("relay_url"))
    out.append(String("trust_anchor"))
    out.append(String("version"))
    return out^


def _library_flags() -> List[String]:
    # The valued flags, in the order `--help` lists them.
    var out = List[String]()
    out.append(FLAG_ISSUER_URL)
    out.append(FLAG_REGISTRY_URL)
    out.append(FLAG_NOTIFICATIONS_URL)
    out.append(FLAG_RELAY_URL)
    out.append(FLAG_APP_ID)
    out.append(FLAG_CREDENTIAL_KEY_REF)
    return out^


def _library_help() -> List[String]:
    # One line per entry of `_library_flags`, then --help and --version.
    var out = List[String]()
    out.append(
        String("  --issuer-url=URL  the login service's issuer (required)")
    )
    out.append(
        String("  --registry-url=URL  the registry's base URL (required)")
    )
    out.append(
        String(
            "  --notifications-url=URL  the notification service's base URL"
            " (required)"
        )
    )
    out.append(String("  --relay-url=URL  the relay's base URL (required)"))
    out.append(String("  --app-id=UUID  the app's id, which Register returned"))
    out.append(
        String(
            "  --credential-key-ref=REF  where the app credential's private key"
            " is in the secret store"
        )
    )
    out.append(String("  --help  print every flag and exit"))
    out.append(String("  --version  print the version and exit"))
    return out^


def _is_flag_name(text: String) -> Bool:
    # `--` then lowercase letters, digits and single `-` between them: a
    # name that can be repeated in a message without echoing a value. The
    # callers have checked the leading `--`.
    var b = text.as_bytes()
    if len(b) < 3 or b[2] < UInt8(0x61) or b[2] > UInt8(0x7A):
        return False
    for i in range(3, len(b)):
        if b[i] == UInt8(0x2D):
            if i == len(b) - 1 or b[i + 1] == UInt8(0x2D):
                return False
        elif not _is_lower_alnum(b[i]):
            return False
    return True


def _position(i: Int) -> String:
    return String("argument ") + String(i + 1)


struct AppFlags(Copyable, Movable):
    """The values of a command line that `AppFlags.parse` accepted."""

    var _issuer_url: String
    var _registry_url: String
    var _notifications_url: String
    var _relay_url: String
    var _app_id: Optional[Uuid]
    var _credential_key_ref: Optional[String]
    var _declaration: List[SettingDeclaration]
    var _values: List[Optional[String]]

    def __init__(out self):
        self._issuer_url = String("")
        self._registry_url = String("")
        self._notifications_url = String("")
        self._relay_url = String("")
        self._app_id = Optional[Uuid]()
        self._credential_key_ref = Optional[String]()
        self._declaration = List[SettingDeclaration]()
        self._values = List[Optional[String]]()

    @staticmethod
    def parse(
        args: List[String],
        declaration: List[SettingDeclaration],
        *,
        version: String,
    ) -> AppStart:
        """Read `args` (the command line without the program name) against
        the library's flags and `declaration`. Never raises: a refusal is an
        `AppStart` with exit status 2 and the line to write to standard
        error (see the file header)."""
        for i in range(len(args)):
            if args[i] == FLAG_HELP:
                return AppStart(
                    _kind=_HELP,
                    _text=_help_text(declaration),
                    _flags=Optional[AppFlags](),
                )
        for i in range(len(args)):
            if args[i] == FLAG_VERSION:
                return AppStart(
                    _kind=_VERSION,
                    _text=version.copy(),
                    _flags=Optional[AppFlags](),
                )
        try:
            var flags = _read(args, declaration)
            return AppStart(
                _kind=_RUN, _text=String(""), _flags=Optional[AppFlags](flags^)
            )
        except e:
            return AppStart(
                _kind=_REFUSED, _text=String(e), _flags=Optional[AppFlags]()
            )

    def issuer_url(self) -> String:
        return self._issuer_url.copy()

    def registry_url(self) -> String:
        return self._registry_url.copy()

    def notifications_url(self) -> String:
        return self._notifications_url.copy()

    def relay_url(self) -> String:
        return self._relay_url.copy()

    def app_id(self) raises -> Uuid:
        """The `--app-id` value. Raises `app_framework: --app-id is
        missing` when the line had none."""
        if not self._app_id:
            raise Error(String("app_framework: ") + FLAG_APP_ID + " is missing")
        return self._app_id.value()

    def credential_key_ref(self) raises -> String:
        """The `--credential-key-ref` value. Raises when the line had none."""
        if not self._credential_key_ref:
            raise Error(
                String("app_framework: ") + FLAG_CREDENTIAL_KEY_REF + " is missing"
            )
        return self._credential_key_ref.value().copy()

    def _raw(self, name: String, kind: SettingType) raises -> Optional[String]:
        for i in range(len(self._declaration)):
            if self._declaration[i].name == name:
                if self._declaration[i].kind != kind:
                    raise Error(
                        String("app_framework: setting ")
                        + name
                        + String(" is declared as ")
                        + self._declaration[i].kind.name()
                        + String(", not as ")
                        + kind.name()
                    )
                return self._values[i].copy()
        raise Error(String("app_framework: no setting ") + name + " is declared")

    def get_string(self, name: String) raises -> Optional[String]:
        """The value of the declared `string` setting `name`, or none when an
        optional one was left out. Raises when `name` is not declared, or is
        declared with another type."""
        return self._raw(name, SettingType.string())

    def get_url(self, name: String) raises -> Optional[String]:
        """The value of the declared `url` setting `name` (see
        `get_string`)."""
        return self._raw(name, SettingType.url())

    def get_secret_ref(self, name: String) raises -> Optional[String]:
        """The reference held by the declared `secret_ref` setting `name`
        (see `get_string`). It is the reference, never the secret."""
        return self._raw(name, SettingType.secret_ref())

    def get_integer(self, name: String) raises -> Optional[Int64]:
        """The value of the declared `integer` setting `name` (see
        `get_string`)."""
        var raw = self._raw(name, SettingType.integer())
        if not raw:
            return Optional[Int64]()
        return Optional[Int64](parse_setting_integer(flag_of(name), raw.value()))

    def get_boolean(self, name: String) raises -> Optional[Bool]:
        """The value of the declared `boolean` setting `name` (see
        `get_string`)."""
        var raw = self._raw(name, SettingType.boolean())
        if not raw:
            return Optional[Bool]()
        return Optional[Bool](parse_setting_boolean(flag_of(name), raw.value()))

    def get_duration(self, name: String) raises -> Optional[Int64]:
        """The value of the declared `duration` setting `name`, in seconds
        (see `get_string`)."""
        var raw = self._raw(name, SettingType.duration())
        if not raw:
            return Optional[Int64]()
        return Optional[Int64](
            parse_setting_duration_s(flag_of(name), raw.value())
        )


struct AppStart(Movable):
    """What to do with a command line: run with the flags, or print a text
    and exit with a status."""

    var _kind: Int
    var _text: String
    var _flags: Optional[AppFlags]

    def __init__(
        out self, *, _kind: Int, var _text: String, var _flags: Optional[AppFlags]
    ):
        self._kind = _kind
        self._text = _text^
        self._flags = _flags^

    def runs(self) -> Bool:
        """True when the line was accepted and the app runs."""
        return self._kind == _RUN

    def exit_status(self) -> Int:
        """The status to exit with when the app does not run: 0 after
        `--help` or `--version`, 2 for a refused line; 0 when it runs."""
        if self._kind == _REFUSED:
            return EXIT_REFUSED
        return 0

    def stdout_text(self) -> String:
        """The `--help` listing or the version, each ending in a newline; ""
        otherwise."""
        if self._kind == _HELP or self._kind == _VERSION:
            return self._text + "\n"
        return String("")

    def stderr_line(self) -> String:
        """The one line naming the refused flag, ending in a newline; ""
        otherwise."""
        if self._kind == _REFUSED:
            return self._text + "\n"
        return String("")

    def take_flags(mut self) raises -> AppFlags:
        """The accepted flags. Raises when the app does not run, or when they
        were taken already."""
        if not self._flags:
            raise Error(
                String("app_framework: the command line holds no flags to")
                + String(" run with")
            )
        return self._flags.take()


def _help_text(declaration: List[SettingDeclaration]) -> String:
    var lines = _library_help()
    var out = String("Flags:")
    for i in range(len(lines)):
        out += "\n"
        out += lines[i]
    for i in range(len(declaration)):
        ref d = declaration[i]
        out += "\n  "
        out += d.flag()
        out += "="
        out += d.kind.placeholder()
        out += "  "
        out += d.description
        if d.required:
            out += " (required)"
    return out^


def _check_declaration(declaration: List[SettingDeclaration]) raises:
    var reserved = reserved_setting_names()
    for i in range(len(declaration)):
        ref name = declaration[i].name
        # A declaration built field by field skips the constructor's check.
        if not is_setting_name(name):
            raise Error(
                String("app_framework: declared setting ")
                + String(i + 1)
                + String(" has a name outside the setting grammar")
            )
        for r in range(len(reserved)):
            if reserved[r] == name:
                raise Error(
                    String("app_framework: setting ")
                    + name
                    + String(" is reserved for the library's own flags")
                )
        for j in range(i):
            if declaration[j].name == name:
                raise Error(
                    String("app_framework: setting ")
                    + name
                    + String(" is declared twice")
                )


def _read(
    args: List[String], declaration: List[SettingDeclaration]
) raises -> AppFlags:
    _check_declaration(declaration)
    var library = _library_flags()
    var names = List[String]()
    var values = List[String]()
    for i in range(len(args)):
        ref a = args[i]
        if not a.startswith(String("--")):
            raise Error(
                String("app_framework: unexpected ")
                + _position(i)
                + String(" (flags are --name=value)")
            )
        var eq = a.find(String("=")).or_else(-1)
        if eq < 0:
            if not _is_flag_name(a):
                raise Error(
                    String("app_framework: unexpected ")
                    + _position(i)
                    + String(" (flags are --name=value)")
                )
            raise Error(
                String("app_framework: flag ")
                + a
                + String(" has no value (write ")
                + a
                + String("=VALUE)")
            )
        var name = String(a[byte=0:eq])
        if not _is_flag_name(name):
            raise Error(
                String("app_framework: unknown flag at ") + _position(i)
            )
        var known = False
        for k in range(len(library)):
            if library[k] == name:
                known = True
        for k in range(len(declaration)):
            if declaration[k].flag() == name:
                known = True
        if not known:
            if name == FLAG_HELP or name == FLAG_VERSION:
                raise Error(
                    String("app_framework: flag ") + name + " takes no value"
                )
            raise Error(String("app_framework: unknown flag ") + name)
        if eq == a.byte_length() - 1:
            raise Error(String("app_framework: flag ") + name + " is empty")
        for k in range(len(names)):
            if names[k] == name:
                raise Error(
                    String("app_framework: flag ")
                    + name
                    + " is given more than once"
                )
        names.append(name^)
        values.append(String(a[byte = eq + 1 : a.byte_length()]))

    var out = AppFlags()
    out._issuer_url = _required_url(names, values, FLAG_ISSUER_URL, False)
    out._registry_url = _required_url(names, values, FLAG_REGISTRY_URL, True)
    out._notifications_url = _required_url(
        names, values, FLAG_NOTIFICATIONS_URL, True
    )
    out._relay_url = _required_url(names, values, FLAG_RELAY_URL, True)
    var app = _value_of(names, values, FLAG_APP_ID)
    if app:
        out._app_id = Optional[Uuid](_parse_app_id(app.value()))
    var key_ref = _value_of(names, values, FLAG_CREDENTIAL_KEY_REF)
    if key_ref:
        check_setting_value(
            FLAG_CREDENTIAL_KEY_REF, SettingType.secret_ref(), key_ref.value()
        )
        out._credential_key_ref = key_ref^
    for i in range(len(declaration)):
        ref d = declaration[i]
        var flag = d.flag()
        var v = _value_of(names, values, flag)
        if v:
            check_setting_value(flag, d.kind, v.value())
        elif d.required:
            raise Error(
                String("app_framework: missing required flag ") + flag + "="
            )
        out._declaration.append(d.copy())
        out._values.append(v^)
    return out^


def _value_of(
    names: List[String], values: List[String], flag: String
) -> Optional[String]:
    for i in range(len(names)):
        if names[i] == flag:
            return Optional[String](values[i].copy())
    return Optional[String]()


def _required_url(
    names: List[String], values: List[String], flag: String, path_allowed: Bool
) raises -> String:
    var v = _value_of(names, values, flag)
    if not v:
        raise Error(String("app_framework: missing required flag ") + flag + "=")
    check_environment_url(flag, v.value(), path_allowed)
    return v.value().copy()


def _parse_app_id(value: String) raises -> Uuid:
    var bad = (
        String("app_framework: ")
        + FLAG_APP_ID
        + String(" is not a UUID in lowercase hyphenated form")
    )
    var id: Uuid
    try:
        id = from_hyphenated(value)
    except:
        raise Error(bad)
    # from_hyphenated takes upper case and any hyphens; the flag takes the
    # one canonical spelling, the one Register returned.
    if id.to_hyphenated() != value:
        raise Error(bad)
    return id
