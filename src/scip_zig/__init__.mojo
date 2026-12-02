# =============================================================================
# scip_zig -- a syntactic SCIP indexer for Zig: the definitions of a file.
# =============================================================================
#
#   lexer        Zig text to tokens, brackets matched; SCIP_ZIG_SYNTAX.
#   definitions  ZigDefinition and zig_definitions: every declaration, test
#                block, usingnamespace, field, enum member and error name of
#                a file, with its SCIP symbol, ranges, visibility, signature
#                and doc comment; the ZIG_* kinds; SCIP_ZIG_PATH.
#   document     index_zig_file: the definitions as a SCIP document;
#                ZIG_LANGUAGE_VERSION, the indexer's id and version.
#   scopes       the lexical scopes of a file and the names they bind.
#   references   zig_index_files: the references of a set of files, each
#                resolved to a definition of the set or unresolved with a
#                ZIG_UNRESOLVED_* reason; their SCIP documents and a table
#                of the counts.
#   report_cli   run_unresolved_report: the unresolved_report program's
#                command line.
# =============================================================================

from .definitions import (
    SCIP_ZIG_PATH,
    SCIP_ZIG_SCHEME,
    ZIG_CONST,
    ZIG_ENUM,
    ZIG_ENUM_MEMBER,
    ZIG_ERROR_NAME,
    ZIG_ERROR_SET,
    ZIG_FIELD,
    ZIG_FN,
    ZIG_OPAQUE,
    ZIG_STRUCT,
    ZIG_TEST,
    ZIG_UNION,
    ZIG_USINGNAMESPACE,
    ZIG_VAR,
    ZigDefinition,
    zig_definitions,
    zig_kind_name,
)
from .document import (
    SCIP_ZIG_INDEXER,
    SCIP_ZIG_INDEXER_VERSION,
    ZIG_LANGUAGE_VERSION,
    index_zig_file,
    scip_kind_of,
)
from .lexer import SCIP_ZIG_SYNTAX
from .references import (
    ZIG_UNRESOLVED_COMPTIME,
    ZIG_UNRESOLVED_EXTERNAL,
    ZIG_UNRESOLVED_INFERRED,
    ZIG_UNRESOLVED_UNDECLARED,
    ZIG_UNRESOLVED_VALUE,
    ZigFileIndex,
    ZigReference,
    ZigSource,
    index_zig_files,
    zig_file_document,
    zig_index_files,
    zig_unresolved_name,
    zig_unresolved_report,
)
from .report_cli import run_unresolved_report
