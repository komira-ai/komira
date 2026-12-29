# The fixture program of the SBOM tests (../BUCK): its deps are sbom_mid and sbom_side, its closure those two
# and sbom_leaf.
from sbom_mid import mid
from sbom_side import side


def main():
    print(mid() + side())
