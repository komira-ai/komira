# =============================================================================
# oci_runtime/map.mojo — the text-to-text maps of `config.json`.
# =============================================================================
#
# `annotations` and `linux.resources.unified` are JSON objects of strings.
# `StringMap` holds such an object: each key once (setting a key again
# replaces its value), kept in the byte order of the keys, which is the
# order the writer writes them in.
# =============================================================================


def _before(a: String, b: String) -> Bool:
    """Whether `a` sorts before `b`, byte by byte (a key that is the start
    of another sorts first)."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for i in range(n):
        if x[i] != y[i]:
            return x[i] < y[i]
    return len(x) < len(y)


struct StringMap(Copyable, Movable, Sized):
    """Keys to values, both text, each key once, in the byte order of the
    keys."""

    var _keys: List[String]
    var _values: List[String]

    def __init__(out self):
        self._keys = List[String]()
        self._values = List[String]()

    def set(mut self, key: String, value: String):
        """Gives `key` the value `value`, replacing the value it had."""
        var at = 0
        while at < len(self._keys) and _before(self._keys[at], key):
            at += 1
        if at < len(self._keys) and self._keys[at] == key:
            self._values[at] = value.copy()
            return
        self._keys.insert(at, key.copy())
        self._values.insert(at, value.copy())

    def get(self, key: String) -> Optional[String]:
        """The value of `key`, if it has one."""
        for i in range(len(self._keys)):
            if self._keys[i] == key:
                return Optional[String](self._values[i].copy())
        return None

    def __len__(self) -> Int:
        return len(self._keys)

    def key_at(self, i: Int) -> String:
        """The `i`-th key in byte order (0 to `len - 1`)."""
        return self._keys[i].copy()

    def value_at(self, i: Int) -> String:
        """The value of the `i`-th key in byte order."""
        return self._values[i].copy()
