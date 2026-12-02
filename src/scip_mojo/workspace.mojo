# =============================================================================
# workspace -- the libraries of an index, their deps and their sources.
# =============================================================================
#
# Not resolved yet: a workspace holds nothing and refuses nothing.
# =============================================================================

from .lexer import Token


def declared_type(text: String, tokens: List[Token], at: Int) -> List[String]:
    """The type written for the name at token `at`: none read yet."""
    return List[String]()


struct MojoWorkspace(Movable):
    """The libraries an index resolves references in."""

    def __init__(out self):
        pass

    def add_library(mut self, name: String, import_name: String, deps: List[String]) raises:
        """Adds the library `name`: not kept yet."""
        pass

    def add_source(mut self, library: String, path: String, text: String, relative_path: String) raises:
        """Adds a source of `library`: not kept yet."""
        pass
