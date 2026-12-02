# =============================================================================
# scip_proto -- a syntactic indexer of `.proto` files, to SCIP documents.
# =============================================================================
#
#   index    index_proto_files: one SCIP document per file, with every
#            message, field, enum, enum value, service and method as a
#            symbol, and every type name resolved to its definition across
#            the files' imports the way protoc resolves it; the names and
#            imports that do not resolve, with why. ProtoSource, ProtoIndex,
#            ProtoUnresolved, ProtoMissingImport, the PROTO_UNRESOLVED_*
#            reasons, and the scheme, language and position encoding every
#            document carries.
#   lexer    the tokens of a file, with positions and leading comments;
#            SCIP_PROTO_SYNTAX, the token every parse refusal begins with.
#   parser   one file's package, imports, definitions and type names.
# =============================================================================

from .index import (
    PROTO_UNRESOLVED_NOT_A_TYPE,
    PROTO_UNRESOLVED_NOT_FOUND,
    PROTO_UNRESOLVED_NOT_IMPORTED,
    SCIP_PROTO_INPUT,
    SCIP_PROTO_LANGUAGE,
    SCIP_PROTO_POSITION_ENCODING,
    SCIP_PROTO_SCHEME,
    ProtoIndex,
    ProtoMissingImport,
    ProtoSource,
    ProtoUnresolved,
    index_proto_files,
)
from .lexer import SCIP_PROTO_SYNTAX
