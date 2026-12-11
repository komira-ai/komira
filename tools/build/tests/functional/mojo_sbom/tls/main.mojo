# The TLS fixture program of the SBOM tests (../BUCK): it links s2n-tls, which links aws-lc, and imports
# sbom_side. It calls s2n's init and cleanup so the archives' objects are in the program.
from std.ffi import external_call

from sbom_side import side


def main():
    # FFI-BOUNDARY: s2n's init and cleanup take no argument and return an int status; no pointer crosses
    # either call. s2n_init sets up s2n's process-wide state (and aws-lc's) inside the library, which owns
    # it; s2n_cleanup frees it before the program exits. Nothing here holds or frees memory of theirs.
    var init = external_call["komira_s2n_init", Int32]()
    var cleanup = external_call["komira_s2n_cleanup", Int32]()
    print(side(), init, cleanup)
