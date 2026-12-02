# =============================================================================
# refs -- one file's uses of names, resolved through its library's closure.
# =============================================================================
#
# Not resolved yet: index_references refuses every file.
# =============================================================================

from .index import MojoIndex
from .workspace import MojoWorkspace


def index_references(mut ws: MojoWorkspace, library: String, path: String) raises -> MojoIndex:
    """The file at `path` of `library` indexed with its references.

    Raises:
        An Error beginning `scip_mojo:`: references are not resolved yet.
    """
    raise Error("scip_mojo: references are not resolved yet")
