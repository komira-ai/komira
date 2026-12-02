"""Text a scanner must step over.

def in_docstring():
    pass

struct InDocstring:
    var field: Int
"""

var counter: Int = 0
"""A module-level variable."""

comptime QUOTES = '"""'
comptime HASH = "# not a comment"


def after_strings() -> String:
    var s = "def not_here(): pass"  # struct NotHereEither:
    return s


# def commented_out():
#     pass


comptime Ünïcode = 0  # a name that is not ASCII
comptime TAIL = "é"; comptime AFTER_SEMICOLON = 1


def `with space`() -> Int:
    return 0


def outer():
    var x = 1; var y = 2
    pass
