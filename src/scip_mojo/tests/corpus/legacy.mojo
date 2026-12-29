"""Spellings an earlier Mojo took and the pinned compiler refuses: `fn`,
`alias` and `__del__`, still read as `def`, `comptime` and `__deinit__`."""


fn legacy_function(x: Int) -> Int:
    return x


alias LEGACY_ALIAS = 1


struct Legacy:
    alias Member = Int

    fn method(self):
        pass

    fn __del__(owned self):
        pass
