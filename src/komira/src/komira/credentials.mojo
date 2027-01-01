"""`Credential`: who reads a `files` source, as a value the program builds and
holds. Building one does no I/O and calls no library.

    from komira import aws_keys, files, scan_parquet

    def main() raises:
        var lake = files("s3://lake/trips/*.parquet", credential=aws_keys("lake", key_id="...", secret="..."), region="us-east-1")
        print(scan_parquet(lake).collect())

A credential has a name and the fields the library seals into the engine's
secret store, as the session's value of that name, when a frame is run
(komira_credential_add, _set and _seal). The name goes into the source's
binding (`komira_bind_source`), which reads with the sealed value; the frame's
plan carries the binding's name (`#frame-source-<n>`), the object keys and the
schema, and neither the credential's name nor its fields. The kinds a file source takes are
`aws_keys` and `aws_profile` (for `s3://`), `gcp_token` (for `gs://`), `azure_key` and
`azure_sas` (for `az://`, `abfs://` and `abfss://`), and the two built-in ones,
`ambient` (the process's own identity, the default) and `anonymous` (an
unsigned read).

Arguments are checked when the credential is built, before any library call:
a name outside 1 to 128 ASCII letters, digits, `_`, `.` and `-`, a reserved
name, and an empty value, one with a NUL byte or one over 4096 bytes are
refused (ARGUMENT_INVALID at stage SETUP). No message quotes a name or a value
it refuses, since either may be a pasted secret. A credential writes its kind,
its name and the settings that are not secret, and each secret as `<set>`.
"""

from komira_error import ARGUMENT_INVALID, KomiraError, Stage

# The kinds and the fields of ABI 1.2 (src/so/abi/komira.tsv) a file source
# takes.
comptime KOMIRA_CRED_AWS_KEYS = 1
comptime KOMIRA_CRED_AWS_PROFILE = 2
comptime KOMIRA_CRED_GCP_TOKEN = 4
comptime KOMIRA_CRED_AZURE_KEY = 5
comptime KOMIRA_CRED_AZURE_SAS = 6

comptime KOMIRA_FIELD_KEY_ID = 1
comptime KOMIRA_FIELD_SECRET = 2
comptime KOMIRA_FIELD_SESSION_TOKEN = 3
comptime KOMIRA_FIELD_PROFILE = 4
comptime KOMIRA_FIELD_TOKEN = 6
comptime KOMIRA_FIELD_ACCOUNT = 7
comptime KOMIRA_FIELD_KEY = 8
comptime KOMIRA_FIELD_SAS = 9

# A built-in credential has no kind of the library: it is only a name.
comptime _BUILT_IN = 0

# The longest value a field takes, in UTF-8 bytes: the library's bound.
comptime MAX_VALUE_BYTES = 4096


@fieldwise_init
struct _Field(Copyable, Movable):
    """One field of a credential: the keyword that sets it, the library's
    field number, its value and whether it is a secret."""

    var setting: String
    var field: Int
    var value: String
    var secret: Bool


struct Credential(Copyable, Movable, Writable):
    """Who reads a source: a built-in name, or a kind with its fields. Build
    one with `aws_keys`, `aws_profile`, `gcp_token`, `azure_key`, `azure_sas`, `ambient` or
    `anonymous`."""

    var _label: String
    var _kind: Int
    var _name: String
    var _fields: List[_Field]

    def __init__(out self, *, var _label: String, _kind: Int, var _name: String, var _fields: List[_Field]):
        self._label = _label^
        self._kind = _kind
        self._name = _name^
        self._fields = _fields^

    def name(self) -> String:
        """The name the credential is sealed under: the source's binding
        names it, and the binding reads with the value sealed under it. A
        frame's plan carries the binding's name, not this one."""
        return self._name.copy()

    def write_to(self, mut writer: Some[Writer]):
        if self._kind == _BUILT_IN:
            writer.write(self._label)
            return
        writer.write(self._label, "(", self._name)
        for f in self._fields:
            writer.write(", ", f.setting, "=", "<set>" if f.secret else f.value)
        writer.write(")")

    def _is_built_in(self) -> Bool:
        return self._kind == _BUILT_IN

    def _is_ambient(self) -> Bool:
        return self._kind == _BUILT_IN and self._name == "ambient"


def _refuse(message: String) -> KomiraError:
    return KomiraError(Stage.SETUP, message, code=String(ARGUMENT_INVALID))


def _in_name(b: UInt8) -> Bool:
    """Whether `b` may be in a name: an ASCII letter or digit, `_`, `.` or `-`."""
    return (
        (b >= UInt8(ord("a")) and b <= UInt8(ord("z")))
        or (b >= UInt8(ord("A")) and b <= UInt8(ord("Z")))
        or (b >= UInt8(ord("0")) and b <= UInt8(ord("9")))
        or b == UInt8(ord("_"))
        or b == UInt8(ord("."))
        or b == UInt8(ord("-"))
    )


def _check_name(name: String) raises KomiraError:
    var bytes = name.as_bytes()
    if len(bytes) < 1 or len(bytes) > 128:
        raise _refuse("a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'")
    for b in bytes:
        if not _in_name(b):
            raise _refuse("a credential name must be 1 to 128 ASCII letters, digits, '_', '.' or '-'")
    var lower = name.lower()
    if lower == "ambient" or lower == "anonymous":
        raise _refuse("the credential names ambient and anonymous are reserved: use ambient() or anonymous()")


def _check_value(setting: String, value: String) raises KomiraError:
    """`value` of the field the keyword `setting` sets, checked as the library
    checks it: not empty, no NUL byte, at most MAX_VALUE_BYTES bytes."""
    if value == "":
        raise _refuse(setting + "= is empty")
    if value.find("\0").or_else(-1) >= 0:
        raise _refuse(setting + "= holds a NUL byte")
    if len(value.as_bytes()) > MAX_VALUE_BYTES:
        raise _refuse(setting + "= is longer than " + String(MAX_VALUE_BYTES) + " bytes of UTF-8")


def _defined(label: String, kind: Int, name: String, var fields: List[_Field]) raises KomiraError -> Credential:
    _check_name(name)
    for f in fields:
        _check_value(f.setting, f.value)
    return Credential(_label=label.copy(), _kind=kind, _name=name.copy(), _fields=fields^)


def aws_keys(name: String, *, key_id: String, secret: String, session_token: Optional[String] = None) raises KomiraError -> Credential:
    """Static AWS keys named `name`: `key_id` and `secret`, and a
    `session_token` for temporary keys. It reads `s3://` sources."""
    var fields = List[_Field]()
    fields.append(_Field("key_id", KOMIRA_FIELD_KEY_ID, key_id.copy(), True))
    fields.append(_Field("secret", KOMIRA_FIELD_SECRET, secret.copy(), True))
    if session_token:
        fields.append(_Field("session_token", KOMIRA_FIELD_SESSION_TOKEN, session_token.value().copy(), True))
    return _defined("AwsKeys", KOMIRA_CRED_AWS_KEYS, name, fields^)


def aws_profile(name: String, *, profile: String) raises KomiraError -> Credential:
    """A profile of the shared AWS files, `profile`, named `name`, for `s3://`
    sources. The profile's name is not a secret, so the credential writes it.
    The library seals it, but a frame over an `s3://` source that names one is
    refused when the source is bound (BIND_SOURCE_UNSUPPORTED, saying to seal
    `aws_keys`), before any request: no file of a profile is read."""
    return _defined(
        "AwsProfile", KOMIRA_CRED_AWS_PROFILE, name, [_Field("profile", KOMIRA_FIELD_PROFILE, profile.copy(), False)]
    )


def gcp_token(name: String, *, token: String) raises KomiraError -> Credential:
    """A Google OAuth access token named `name`. It reads `gs://` sources."""
    return _defined("GcpToken", KOMIRA_CRED_GCP_TOKEN, name, [_Field("token", KOMIRA_FIELD_TOKEN, token.copy(), True)])


def azure_key(name: String, *, account: String, key: String) raises KomiraError -> Credential:
    """An Azure storage `account` and its Shared Key, named `name`. It reads
    `az://`, `abfs://` and `abfss://` sources."""
    return _defined(
        "AzureKey",
        KOMIRA_CRED_AZURE_KEY,
        name,
        [_Field("account", KOMIRA_FIELD_ACCOUNT, account.copy(), False), _Field("key", KOMIRA_FIELD_KEY, key.copy(), True)],
    )


def azure_sas(name: String, *, account: String, sas: String) raises KomiraError -> Credential:
    """An Azure storage `account` and a shared access signature, named
    `name`. It reads `az://`, `abfs://` and `abfss://` sources."""
    return _defined(
        "AzureSas",
        KOMIRA_CRED_AZURE_SAS,
        name,
        [_Field("account", KOMIRA_FIELD_ACCOUNT, account.copy(), False), _Field("sas", KOMIRA_FIELD_SAS, sas.copy(), True)],
    )


def ambient() -> Credential:
    """The process's own identity: a local path's only credential, and the
    default of `files`."""
    return Credential(_label="ambient", _kind=_BUILT_IN, _name="ambient", _fields=List[_Field]())


def anonymous() -> Credential:
    """No credential: requests are not signed."""
    return Credential(_label="anonymous", _kind=_BUILT_IN, _name="anonymous", _fields=List[_Field]())
