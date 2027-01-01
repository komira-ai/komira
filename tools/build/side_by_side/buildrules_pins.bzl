"""The buildrules release whose command line the side-by-side check runs (README.md): fetched by its
URL and checked against its SHA-256 and its length in bytes (`pinned_file`), never built here and
never `latest`. A bump is one change of this file: the version, the URL, and the sha256 and size of
the `buildrules-cli-<version>-linux-x86_64.tar.gz` asset, which the release's notes and its
SHA256SUMS give.
"""

BUILDRULES_VERSION = "0.0.125"

BUILDRULES_CLI = {
    "member": "buildrules-cli-{v}-linux-x86_64/buildrules".format(v = BUILDRULES_VERSION),
    "sha256": "8d76ce78135b3df0a0a715739a44f7a0d4330816468e559726e8e32e06fcfd10",
    "size": 3200426,
    "url": "https://github.com/komira-ai/buildrules/releases/download/v{v}/buildrules-cli-{v}-linux-x86_64.tar.gz".format(v = BUILDRULES_VERSION),
}
