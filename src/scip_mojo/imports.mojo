# =============================================================================
# imports -- the names a Mojo file's import statements bind.
# =============================================================================
#
# Not read yet: no statement binds a name.
# =============================================================================

from .lexer import LogicalLine


@fieldwise_init
struct ImportBinding(Copyable, Movable):
    """A name an import statement binds.

    Fields:
        local: The name bound in the file; empty for a star import.
        module: The absolute dotted module it comes from.
        member: The member of `module` it is; empty for the module itself,
            `*` for a star import.
        line: The index of the statement's logical line.
        token: The index in that line of the imported member's name, or -1.
    """

    var local: String
    var module: String
    var member: String
    var line: Int
    var token: Int


def is_import(text: String, line: LogicalLine) -> Bool:
    """Whether `line` is an import statement: not read yet, so never."""
    return False


def import_bindings(text: String, lines: List[LogicalLine], module: String, is_package: Bool) -> List[ImportBinding]:
    """The bindings of every import statement of the file: none yet."""
    return List[ImportBinding]()
