# =============================================================================
# objectstore_s3/url_decode.mojo -- a listed name S3 sent URL-encoded
# =============================================================================
#
# ListObjectsV2 is asked for names with `encoding-type=url` (store.mojo), so a
# key holding a byte XML 1.0 cannot carry survives the XML answer;
# `s3_url_decode` turns each name back into the key S3 holds.
# =============================================================================


def _hex(c: UInt8) -> Int:
    var v = Int(c)
    if v >= 48 and v <= 57:
        return v - 48
    if v >= 65 and v <= 70:
        return v - 55
    if v >= 97 and v <= 102:
        return v - 87
    return -1


def s3_url_decode(s: String) raises -> String:
    """A name S3 sent with `encoding-type=url`, decoded as botocore's
    `decode_list_object_v2` does (`unquote_plus`): `%XX` is a byte and `+`
    a space. Refuses a `%` not followed by two hex digits."""
    var b = s.as_bytes()
    var out = List[UInt8](capacity=len(b))
    var i = 0
    while i < len(b):
        var c = b[i]
        if c == UInt8(0x2B):
            out.append(UInt8(0x20))
            i += 1
        elif c == UInt8(0x25):
            if i + 2 >= len(b):
                raise Error("a URL-encoded name ends inside an escape: " + s)
            var hi = _hex(b[i + 1])
            var lo = _hex(b[i + 2])
            if hi < 0 or lo < 0:
                raise Error("a URL-encoded name holds a bad escape: " + s)
            out.append(UInt8(hi * 16 + lo))
            i += 3
        else:
            out.append(c)
            i += 1
    # S3 keys are UTF-8, so the decoded bytes are the UTF-8 key S3 holds.
    return String(unsafe_from_utf8=Span(out))
