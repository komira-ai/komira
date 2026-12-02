# =============================================================================
# scip_mojo -- a syntactic SCIP indexer for Mojo: the definitions of one file.
# =============================================================================
#
#   index      index_mojo_source and MojoIndex: one source file's structs,
#              traits, functions, methods, fields, `comptime`s and
#              module-level `var`s as global symbols, and the parameters and
#              body locals as local symbols, with the name's range, the
#              declaration's (or block's) enclosing range, the enclosing
#              symbol and the docstring as tainted data (doc_as_data).
#
# It reads text, not a parse tree checked by the compiler: its precision is
# SCIP_MOJO_PRECISION_SYNTACTIC.
# =============================================================================

from .index import (
    SCIP_MOJO_DOC_INFO,
    SCIP_MOJO_LANGUAGE,
    SCIP_MOJO_PRECISION_SYNTACTIC,
    SCIP_MOJO_SCHEME,
    MojoIndex,
    doc_as_data,
    index_mojo_source,
)
