# =============================================================================
# password/password_policy.mojo: what a new password must be.
# =============================================================================
#
# A new password (at sign-up, at accepting an invite, at a password change)
# must be at least MIN_PASSWORD_LEN and at most MAX_PASSWORD_LEN characters,
# counted in Unicode code points, and must not equal, ignoring ASCII case, one
# of twenty common passwords that would pass the length floor. The length is
# counted in code points because the refusal says "characters": a count of
# UTF-8 bytes would let five CJK characters (15 bytes) through a 10-character
# floor. The ceiling bounds the work of hashing a password: MAX_PASSWORD_LEN
# code points are at most 4 bytes each, so every password this policy accepts
# is within the hash's MAX_PASSWORD_BYTES.
#
# Pure: no I/O. `String` in, a `PasswordCheck` value out.
# =============================================================================


comptime MIN_PASSWORD_LEN: Int = 10
"""The fewest Unicode code points a password may have."""

comptime MAX_PASSWORD_LEN: Int = 256
"""The most Unicode code points a password may have."""

comptime _ASCII_UPPER_A: UInt8 = 0x41
comptime _ASCII_UPPER_Z: UInt8 = 0x5A
comptime _ASCII_CASE_BIT: UInt8 = 0x20


struct PasswordCheck(Copyable, Movable):
    """The answer of `check_password`: `ok`, and when it is False the message a
    caller shows (the body of a 422)."""

    var ok: Bool
    var message: String

    def __init__(out self, ok: Bool, var message: String):
        self.ok = ok
        self.message = message^

    @staticmethod
    def pass_() -> PasswordCheck:
        """The password is acceptable; the message is empty."""
        return PasswordCheck(True, String(""))

    @staticmethod
    def too_short() -> PasswordCheck:
        """Fewer than MIN_PASSWORD_LEN code points."""
        return PasswordCheck(
            False, String("password must be at least 10 characters")
        )

    @staticmethod
    def too_long() -> PasswordCheck:
        """More than MAX_PASSWORD_LEN code points."""
        return PasswordCheck(
            False, String("password must be at most 256 characters")
        )

    @staticmethod
    def too_common() -> PasswordCheck:
        """One of the common passwords, in any ASCII case."""
        return PasswordCheck(
            False,
            String("password is too common — choose a less-guessable password"),
        )


def check_password(password: String) -> PasswordCheck:
    """Check a new password: the length first, then the common list. The
    password is taken as given: nothing is trimmed or normalized."""
    var length = password.count_codepoints()
    if length < MIN_PASSWORD_LEN:
        return PasswordCheck.too_short()
    if length > MAX_PASSWORD_LEN:
        return PasswordCheck.too_long()
    if _is_common(password):
        return PasswordCheck.too_common()
    return PasswordCheck.pass_()


def _is_common(password: String) -> Bool:
    var common = _common_passwords()
    for i in range(len(common)):
        if _equal_ignoring_ascii_case(password, common[i]):
            return True
    return False


def _equal_ignoring_ascii_case(password: String, common: String) -> Bool:
    """True iff the two have the same bytes once A-Z are read as a-z. `common`
    is lower case. A byte outside A-Z is compared as it is, so a non-ASCII
    letter never matches an ASCII one."""
    var a = password.as_bytes()
    var b = common.as_bytes()
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        var c = a[i]
        if c >= _ASCII_UPPER_A:
            if c <= _ASCII_UPPER_Z:
                c = c | _ASCII_CASE_BIT
        if c != b[i]:
            return False
    return True


def _common_passwords() -> List[String]:
    """The refused passwords, lower case, each at least MIN_PASSWORD_LEN long:
    the common ones a length check alone would let through."""
    var out = List[String]()
    out.append(String("password12"))
    out.append(String("password123"))
    out.append(String("password1234"))
    out.append(String("1234567890"))
    out.append(String("12345678901"))
    out.append(String("123456789012"))
    out.append(String("qwerty1234"))
    out.append(String("qwertyuiop"))
    out.append(String("1q2w3e4r5t"))
    out.append(String("passw0rd12"))
    out.append(String("iloveyou12"))
    out.append(String("letmein123"))
    out.append(String("welcome123"))
    out.append(String("admin12345"))
    out.append(String("abc123abc1"))
    out.append(String("password!1"))
    out.append(String("monkey1234"))
    out.append(String("trustno123"))
    out.append(String("changeme12"))
    out.append(String("0123456789"))
    return out^
