# =============================================================================
# index -- one Mojo source file's definitions as a SCIP document.
# =============================================================================
#
# The interface only: the indexer writes no definition yet.
# =============================================================================

from kg_scip import ScipDocument

comptime SCIP_MOJO_SCHEME: String = "scip-mojo"
"""The scheme of every global symbol this indexer writes."""
comptime SCIP_MOJO_LANGUAGE: String = "mojo"
"""The `language` of every document this indexer writes."""
comptime SCIP_MOJO_PRECISION_SYNTACTIC: String = "syntactic"
"""The precision of this indexer's output: read from the text, not checked
by a compiler."""
comptime SCIP_MOJO_DOC_INFO: String = "text data tainted"
"""The info string of the fence a docstring is written in."""


struct MojoIndex(Copyable, Movable):
    """What the indexer wrote for one file.

    Fields:
        document: The file's SCIP document: its definitions.
        precision: How the document was made; `SCIP_MOJO_PRECISION_SYNTACTIC`.
    """

    var document: ScipDocument
    var precision: String

    def __init__(out self, var document: ScipDocument, var precision: String):
        self.document = document^
        self.precision = precision^


def doc_as_data(text: String) -> String:
    """`text` as the indexer writes a docstring into `documentation`."""
    return text


def index_mojo_source(relative_path: String, module: String, text: String) raises -> MojoIndex:
    """The definitions of the Mojo source `text`: none yet."""
    var doc = ScipDocument(relative_path, SCIP_MOJO_LANGUAGE)
    doc.position_encoding = 1
    return MojoIndex(doc^, SCIP_MOJO_PRECISION_SYNTACTIC)
