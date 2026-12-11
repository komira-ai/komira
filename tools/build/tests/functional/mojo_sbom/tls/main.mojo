# The TLS fixture program of the SBOM tests (../BUCK): it links s2n-tls, which links aws-lc, and imports
# sbom_side. It calls s2n's init and cleanup so the archives' objects are in the program.
from std.ffi import external_call

from sbom_side import side


def main():
    var init = external_call["komira_s2n_init", Int32]()
    var cleanup = external_call["komira_s2n_cleanup", Int32]()
    print(side(), init, cleanup)
