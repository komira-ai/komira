"""Spellings an earlier Mojo took and the pinned compiler refuses: `fn` and
`alias`. They are still read as `def` and `comptime`."""


fn legacy_function(x: Int) -> Int:
    return x


alias LEGACY_ALIAS = 1


struct Legacy:
    alias Member = Int

    fn method(self):
        pass
