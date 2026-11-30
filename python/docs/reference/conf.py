"""The Sphinx configuration of the Python reference (build_reference.py copies
it beside the pages it writes).

The output holds nothing that changes between builds of the same docstrings: no
build date, no copyright year, no Sphinx version footer, no source files, and
no network access (no intersphinx).
"""

project = "komira"
copyright = ""
version = ""
release = ""
language = "en"

extensions = ["sphinx.ext.autodoc"]

# The docstrings write `name` for a name or a value: code, not a cross reference.
default_role = "literal"

autodoc_member_order = "alphabetical"
autodoc_typehints = "signature"
autodoc_typehints_format = "short"

html_theme = "alabaster"
html_title = "komira reference"
html_last_updated_fmt = None
html_show_copyright = False
html_show_sphinx = False
html_copy_source = False
html_show_sourcelink = False
html_use_index = False
html_domain_indices = False
html_permalinks_icon = "#"
