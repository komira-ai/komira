# =============================================================================
# scip_mojo -- a syntactic SCIP indexer for Mojo: definitions and references.
# =============================================================================
#
#   index      index_mojo_source and MojoIndex: one source file's structs,
#              traits, functions, methods, fields, `comptime`s and
#              module-level `var`s as global symbols, and the parameters and
#              body locals as local symbols, with the name's range, the
#              declaration's (or block's) enclosing range, the enclosing
#              symbol and the docstring as tainted data (doc_as_data).
#   imports    the names a file's import statements bind.
#   lexer      the logical lines of a source and their tokens.
#   refs       index_references: a file of a workspace with each use of a
#              name resolved through its library's deps closure: a
#              reference, a possible reference (an attribute of a value of
#              unknown type) or unresolved, with the reason.
#   signature  the names a header's parameter lists and targets bind.
#   workspace  MojoWorkspace: libraries, their deps and sources, and the
#              lookups of a name in a module, through imports.
#
# It reads text, not a parse tree checked by the compiler: its precision is
# SCIP_MOJO_PRECISION_SYNTACTIC.
# =============================================================================

from .index import (
    SCIP_MOJO_DOC_INFO,
    SCIP_MOJO_LANGUAGE,
    SCIP_MOJO_PRECISION_SYNTACTIC,
    SCIP_MOJO_SCHEME,
    SCIP_MOJO_UNRESOLVED_EXTERNAL,
    SCIP_MOJO_UNRESOLVED_MISSING,
    SCIP_MOJO_UNRESOLVED_UNBOUND,
    MojoIndex,
    MojoUse,
    doc_as_data,
    index_mojo_source,
)
from .refs import index_references
from .workspace import MojoWorkspace
