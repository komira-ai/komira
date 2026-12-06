# =============================================================================
# mysql_wire/scramble.mojo: the caching_sha2_password fast-path response.
# =============================================================================
#
# MySQL's caching_sha2_password client answers the server's 20-byte nonce
# with (the MySQL server source, sql/auth/sha2_password_common.cc,
# Generate_scramble):
#
#   XOR( SHA256(password), SHA256( SHA256(SHA256(password)) || nonce ) )
#
# and with nothing for an empty password. The full path (the server asks for
# the password itself, 0x01 0x04) sends the password and a NUL, which this
# client does only inside TLS (connection.mojo).
#
# Every intermediate digest is wiped before it is dropped, and the result is
# built in one allocation of its full size.
# =============================================================================

from crypto.sha256 import sha256
from crypto.zeroize import zeroize_inline_array, zeroize_list


def caching_sha2_scramble(
    password: Span[UInt8, _], nonce: Span[UInt8, _]
) -> List[UInt8]:
    """The 32-byte fast-path response for `password` and the server's
    `nonce`, or an empty list for an empty password. The caller wipes the
    result once it is sent."""
    var out = List[UInt8](capacity=32)
    if len(password) == 0:
        return out^
    var stage1 = sha256(password)
    var stage2 = sha256(Span[UInt8](stage1))
    var input = List[UInt8](capacity=32 + len(nonce))
    input.extend(Span[UInt8](stage2))
    input.extend(nonce)
    var digest = sha256(Span[UInt8](input))
    for i in range(32):
        out.append(stage1[i] ^ digest[i])
    zeroize_inline_array(stage1)
    zeroize_inline_array(stage2)
    zeroize_inline_array(digest)
    zeroize_list(input)
    return out^
