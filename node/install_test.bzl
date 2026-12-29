"""What //node:install_test installs and runs (node/BUCK), named here so that
its failing cases (tools/build/tests/negative/node) take the same files.

    INSTALL_TESTS     the test files node --test runs from the project
    INSTALL_DATA      {path in the project: file}: the tests, the fixtures
                      and the stand-in stores they read, exported by node/BUCK,
                      and the npm smoke's program, exported by release/ci/BUCK
    INSTALL_REGISTRY  the pinned tarballs npm resolves apache-arrow (the
                      peer), its dependencies and theirs to
    INSTALL_NODES     the Node.js lines the test runs on
    INSTALL_NODES_MACOS
                      the same lines' macOS arm64 Node.js, which the macOS
                      install test (:install_test_macos_arm64) runs on
"""

load("@komira//third_party/node:pins.bzl", "NPM", "NPM_INSTALL_ONLY")

INSTALL_TESTS = [
    "commonjs.test.cjs",
    "install.test.ts",
    "objectstore.test.ts",
    "smoke.test.ts",
]

INSTALL_FILES = INSTALL_TESTS + [
    "fixtures/sales.csv",
    "fixtures/sales.ndjson",
    "fixtures/sales.parquet",
    "store_fakes.ts",
]

# The npm smoke's program (release/ci/npm_smoke/smoke.mjs) beside the tests,
# where smoke.test.ts runs it.
def _install_data():
    data = {f: "komira//node:install/" + f for f in INSTALL_FILES}
    data["smoke.mjs"] = "komira//release/ci:npm_smoke/smoke.mjs"
    return data

INSTALL_DATA = _install_data()

# What npm installs for the peer dependency: apache-arrow and its
# `dependencies`, and @types/node's.
_ARROW_CLOSURE = ["apache-arrow", "flatbuffers", "json-with-bigint", "tslib", "@types/node", "undici-types"]

def _pinned_tarball(name):
    for p in NPM + NPM_INSTALL_ONLY:
        if p["name"] == name:
            return "komira//third_party/node:" + p["file"]
    fail("third_party/node/pins.bzl pins no npm package {}".format(name))

INSTALL_REGISTRY = [_pinned_tarball(n) for n in _ARROW_CLOSURE]

INSTALL_NODES = [
    "komira//third_party/node:node_22",
    "komira//third_party/node:node",
    "komira//third_party/node:node_26",
]

INSTALL_NODES_MACOS = [
    "komira//third_party/node:node_22_macos_arm64",
    "komira//third_party/node:node_macos_arm64",
    "komira//third_party/node:node_26_macos_arm64",
]
