# The checksums the fake S3 (fake_s3.mojo) holds a request body to, as S3
# does: the `x-amz-checksum-<algorithm>` headers of a PutObject or an
# UploadPart are checksums of its body, and a value that is not the body's
# is answered 400 BadDigest. A body with no such header is taken unchecked.
# Only CRC32 is computed here; a body sent with another algorithm's header
# is answered 501 NotImplemented, so a client that sends one is told, not
# passed.
#
# The CRC-32 is written here, not taken from the client under test: the
# fake is the check on what the client computes.


# The reflected CRC-32 polynomial (ISO-HDLC), the one S3's CRC32 names.
comptime _POLY: UInt32 = 0xEDB88320
comptime _B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"


def crc32_base64(data: Span[UInt8, _]) -> String:
    """The value S3 takes for `data` in `x-amz-checksum-crc32` and in a
    part's `<ChecksumCRC32>`: the base64 of its CRC-32, the four bytes
    big-endian. `AAAAAA==` for no bytes, `y/Q5Jg==` for "123456789"."""
    var table = List[UInt32](capacity=256)
    for i in range(256):
        var c = UInt32(i)
        for _ in range(8):
            c = (c >> 1) ^ (_POLY if (c & 1) != 0 else UInt32(0))
        table.append(c)
    var crc = UInt32(0xFFFFFFFF)
    for i in range(len(data)):
        crc = table[Int((crc ^ UInt32(data[i])) & 0xFF)] ^ (crc >> 8)
    crc ^= 0xFFFFFFFF
    var b0 = Int(crc >> 24)
    var b1 = Int((crc >> 16) & 0xFF)
    var b2 = Int((crc >> 8) & 0xFF)
    var b3 = Int(crc & 0xFF)
    var a = _B64.as_bytes()
    var out = List[UInt8](capacity=8)
    out.append(a[b0 >> 2])
    out.append(a[((b0 & 3) << 4) | (b1 >> 4)])
    out.append(a[((b1 & 15) << 2) | (b2 >> 6)])
    out.append(a[b2 & 63])
    out.append(a[b3 >> 2])
    out.append(a[(b3 & 3) << 4])
    out.append(UInt8(0x3D))
    out.append(UInt8(0x3D))
    return String(unsafe_from_utf8=Span(out))


def is_body_checksum_header(name: String) -> Bool:
    """Whether the lower-cased header `name` is a checksum of the body
    (`x-amz-checksum-<algorithm>`), not `x-amz-checksum-algorithm` or
    `x-amz-checksum-type`, which name the checksum an upload is made
    with."""
    return (
        name.startswith("x-amz-checksum-")
        and name != "x-amz-checksum-algorithm"
        and name != "x-amz-checksum-type"
    )


def body_checksum_fault(names: List[String], values: List[String], body: Span[UInt8, _]) -> String:
    """The S3 error code a PutObject or UploadPart body is answered with
    for its checksum headers (`names` lower-cased, `values` as sent):
    `BadDigest` for an `x-amz-checksum-crc32` that is not the body's,
    `NotImplemented` for another algorithm's header, "" when there is
    nothing to refuse (no header at all, too)."""
    for i in range(len(names)):
        if names[i] != "x-amz-checksum-crc32":
            return String("NotImplemented")
        if values[i] != crc32_base64(body):
            return String("BadDigest")
    return String("")
