# =============================================================================
# zip/errors.mojo -- the names a refusal of the zip reader starts with.
# =============================================================================
#
# Every refusal raises `Error("<NAME>: <what was found>")`. The names are
# those of the Excel reading design (docs/design/excel_read.md, "Errors"),
# because a workbook is the archive this reader is built for; the text after
# the colon names the member, the record or the numbers that disagree.
#
#   name                          when
#   XLSX_NOT_A_ZIP                the file starts with neither the zip nor the
#                                 OLE2 compound-file magic
#   XLSX_COMPOUND_FILE            an OLE2 compound file (a legacy .xls, or a
#                                 password-protected workbook)
#   XLSX_ZIP_CORRUPT              no end record; a directory, zip64 record or
#                                 local header that disagrees with another or
#                                 runs past where it must end; a member that
#                                 ends short, inflates past its declared size
#                                 or fails its CRC-32
#   XLSX_ZIP_ENCRYPTED            a member with the encryption flag (bit 0)
#   XLSX_ZIP_METHOD_UNSUPPORTED   a member compressed with a method other than
#                                 stored (0) or deflate (8)
# =============================================================================

comptime XLSX_NOT_A_ZIP: StaticString = "XLSX_NOT_A_ZIP"
"""The file starts with neither the zip nor the OLE2 magic."""
comptime XLSX_COMPOUND_FILE: StaticString = "XLSX_COMPOUND_FILE"
"""The file is an OLE2 compound file: a legacy `.xls` or a
password-protected workbook."""
comptime XLSX_ZIP_CORRUPT: StaticString = "XLSX_ZIP_CORRUPT"
"""A record is missing, cut short, or disagrees with another, or a member's
data does not match its declared size or CRC-32."""
comptime XLSX_ZIP_ENCRYPTED: StaticString = "XLSX_ZIP_ENCRYPTED"
"""A member is encrypted (general purpose flag bit 0)."""
comptime XLSX_ZIP_METHOD_UNSUPPORTED: StaticString = "XLSX_ZIP_METHOD_UNSUPPORTED"
"""A member is compressed with a method other than stored (0) or deflate
(8)."""


def zip_error(name: StaticString, detail: String) -> Error:
    """The error `<name>: <detail>`."""
    return Error(String(name) + ": " + detail)
