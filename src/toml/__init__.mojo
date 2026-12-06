# =============================================================================
# toml — a TOML 1.0.0 reader: a document's text to a `TomlValue` tree.
# =============================================================================
#
#   * `parse_toml(bytes)`: the document as a table, or a `TomlError` that names
#     the refusal and the line and column where it happened (parse.mojo).
#   * `TomlValue`: one value of any of TOML's ten kinds; `kind()` says which
#     (`TomlKind`). Tables keep their keys in document order; `get(key)` and
#     `at(index)` return references into the tree (value.mojo).
#   * `TomlDateTime`: the four date and time kinds, written in their RFC 3339
#     form (datetime.mojo).
#   * `TomlError`, `TomlRefusal`: every refusal, with its place (error.mojo).
#   * `MAX_NESTING`: how deep tables and arrays may nest.
#
# The package reads text it is given: it opens no file and reads no clock. It
# does not write TOML.
#
# Deps: `proto_codec` (its correctly rounded decimal-to-double reader), and
# the rest of its closure: `encoding`, `json`, `protobuf`.
# =============================================================================

from toml.datetime import TomlDateTime
from toml.error import TomlError, TomlRefusal
from toml.parse import MAX_NESTING, parse_toml
from toml.value import TomlKind, TomlValue
