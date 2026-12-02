# =============================================================================
# kg_scip -- SCIP documents on the protobuf wire, and the symbol id profile.
# =============================================================================
#
#   document    ScipDocument, ScipOccurrence, ScipSymbolInformation and
#               ScipRelationship: encode and decode the SCIP subset the
#               knowledge graph reads, keeping every other field byte for
#               byte; the SCIP_ROLE_* bits of an occurrence.
#   symbol_id   ScipSymbol and ScipDescriptor, format_symbol_id and
#               parse_symbol_id: SCIP's symbol string with the version
#               always `.`, one spelling per symbol.
#   wire        the field walk the decoders share (WireField, next_field,
#               keep_raw, read_string), for a message that carries a SCIP
#               document, and SCIP_MALFORMED.
# =============================================================================

from .document import (
    SCIP_ROLE_DEFINITION,
    SCIP_ROLE_FORWARD_DEFINITION,
    SCIP_ROLE_GENERATED,
    SCIP_ROLE_IMPORT,
    SCIP_ROLE_READ_ACCESS,
    SCIP_ROLE_TEST,
    SCIP_ROLE_WRITE_ACCESS,
    ScipDocument,
    ScipOccurrence,
    ScipRelationship,
    ScipSymbolInformation,
)
from .symbol_id import (
    SCIP_SUFFIX_MACRO,
    SCIP_SUFFIX_META,
    SCIP_SUFFIX_METHOD,
    SCIP_SUFFIX_NAMESPACE,
    SCIP_SUFFIX_PARAMETER,
    SCIP_SUFFIX_TERM,
    SCIP_SUFFIX_TYPE,
    SCIP_SUFFIX_TYPE_PARAMETER,
    SCIP_SYMBOL_ID,
    ScipDescriptor,
    ScipSymbol,
    format_symbol_id,
    parse_symbol_id,
)
from .wire import (
    SCIP_MALFORMED,
    WireField,
    keep_raw,
    next_field,
    read_string,
)
