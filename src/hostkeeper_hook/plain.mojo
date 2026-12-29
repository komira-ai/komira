# =============================================================================
# hostkeeper_hook/plain.mojo -- the spelling rule for the paths a hook
# trusts.
# =============================================================================


def is_plain(path: String) -> Bool:
    """Whether `path` is spelt the way it would be after canonicalising it
    lexically: absolute, no `.` or `..` part, no doubled or trailing slash.
    `/` itself is plain."""
    if not path.startswith("/"):
        return False
    if path == "/":
        return True
    var parts = path[byte=1:].split("/")
    for piece in parts:
        var part = String(piece)
        if part == "" or part == "." or part == "..":
            return False
    return True
