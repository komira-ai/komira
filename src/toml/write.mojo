# =============================================================================
# toml/write.mojo — `write_toml`: a table to the text of a TOML document.
# =============================================================================
#
# Not written yet: `write_toml` returns empty text, so the tests of the writer
# can be built and run before it.
# =============================================================================

from toml.error import TomlError
from toml.value import TomlValue


def write_toml(document: TomlValue) raises TomlError -> String:
    """The text of the TOML document `document`, a table."""
    return String()
