"""The allowlist of the graph check //:python_closure (the root BUCK file;
tools/build/selftest/graph/python_closure.zig says what it refuses).

Python serves only komira's Python surface: its SDK or bindings and their own
tests. No other target depends on it and no other file is Python; CI runs it
only through those tests, in the pull-request sets.

PYTHON_SURFACE: paths of the cell where Python is allowed: a finding of a
target whose package is the path or under it, or of a file under it. Adding
one is a ruling, not a review; the shared library's bindings are one, and the
Python package (python/, docs/design/python_package.md) is another, and the
pandas and polars surfaces' end-to-end tests (src/tests/e2e/pandas_e2e and
polars_e2e, docs/design/dataframe_surface.md section 10) are two more.

PYTHON_CEILING: the findings allowed today, exactly as the check spells them
(`target <label>`, `file <path>`, `exec <path>`). The check fails on an entry
it no longer finds, so a change that removes a violator deletes its entries
here. A new violator has no entry to land with, except the pinned
third_party/python interpreters and wheels that the Python surface's tests and
the komira.dev site build (the Sphinx closure and the macOS CPython targets):
those are added here with the change that pins them, and shrink when it drops
them.
"""

PYTHON_SURFACE = [
    # The hello test of python_binding_test, and the home of the binding tests
    # of the shared library (so).
    "tools/build/examples/python_binding",
    # The Python package (pip install komira, import komira) and its tests
    # (docs/design/python_package.md).
    "python",
    # The end-to-end tests of the pandas and polars surfaces, which fill those
    # surfaces' cells of the surface capability matrix
    # (docs/design/dataframe_surface.md, section 10).
    "src/tests/e2e/pandas_e2e",
    "src/tests/e2e/polars_e2e",
    # The Python package's publish workflow: its user-test jobs set up the Python
    # a user has (actions/setup-python) and pip-install the wheel: from the file
    # and from TestPyPI on every push to main that changes code, and from PyPI
    # in each promotion (docs/ci.md, "pypi.yml: publishing the Python
    # package"). The same file holds the macOS arm64 wheel's jobs (its smoke
    # jobs set up Python on a hosted Mac); it is the one workflow that runs
    # Python, and its only python_closure finding is the setup-python `uses:`
    # line (the run lines start with the driver).
    ".github/workflows/pypi.yml",
]

PYTHON_CEILING = [
    # The pull-request sets build the binding tests of the surface.
    "target komira//ci:pr",
    "target komira//ci:pr_default",

    # The hermetic-Python rules, their runner scripts and their refusal fixture.
    "file tools/build/python/oracle_run.py",
    "file tools/build/python/pyrun.py",
    "file tools/build/python/wheel_install.py",
    "file tools/build/tests/negative/python_oracle/oracle.py",
    "target komira//tools/build/python:oracle_run.py",
    "target komira//tools/build/python:pyrun.py",
    "target komira//tools/build/python:wheel_install.py",

    # The pinned CPython, its wheels and the libraries they load.
    "target komira//third_party/python:alabaster",
    "target komira//third_party/python:alabaster-1.0.0-py3-none-any.whl",
    "target komira//third_party/python:babel",
    "target komira//third_party/python:babel-2.19.0-py3-none-any.whl",
    "target komira//third_party/python:certifi",
    "target komira//third_party/python:certifi-2026.11.20-py3-none-any.whl",
    "target komira//third_party/python:charset-normalizer",
    "target komira//third_party/python:charset_normalizer-3.5.3-py3-none-any.whl",
    "target komira//third_party/python:cloudpickle-3.1.2-py3-none-any.whl",
    "target komira//third_party/python:cloudpickle-cp314",
    "target komira//third_party/python:cloudpickle-cp314t",
    "target komira//third_party/python:cpython",
    "target komira//third_party/python:cpython-3.10.22-20261003-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.11.17-20261003-aarch64-apple-darwin-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.11.17-20261003-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.12.15-20261003-aarch64-apple-darwin-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.12.15-20261003-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.13.16-20261003-aarch64-apple-darwin-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.13.16-20261003-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.14.8-20261003-aarch64-apple-darwin-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.14.8-20261003-x86_64-unknown-linux-gnu-freethreaded-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython-3.14.8-20261003-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz",
    "target komira//third_party/python:cpython310",
    "target komira//third_party/python:cpython311",
    "target komira//third_party/python:cpython311_macos",
    "target komira//third_party/python:cpython312",
    "target komira//third_party/python:cpython312_macos",
    "target komira//third_party/python:cpython314",
    "target komira//third_party/python:cpython314_macos",
    "target komira//third_party/python:cpython314t",
    "target komira//third_party/python:cpython_macos",
    "target komira//third_party/python:docutils",
    "target komira//third_party/python:docutils-0.23-py3-none-any.whl",
    "target komira//third_party/python:duckdb",
    "target komira//third_party/python:duckdb-1.5.6-cp313-cp313-macosx_11_0_arm64.whl",
    "target komira//third_party/python:duckdb-1.5.6-cp313-cp313-manylinux_2_26_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:grpcio",
    "target komira//third_party/python:grpcio-1.84.0-cp313-cp313-macosx_11_0_universal2.whl",
    "target komira//third_party/python:grpcio-1.84.0-cp313-cp313-manylinux2014_x86_64.manylinux_2_17_x86_64.whl",
    "target komira//third_party/python:idna",
    "target komira//third_party/python:idna-3.20-py3-none-any.whl",
    "target komira//third_party/python:imagesize",
    "target komira//third_party/python:imagesize-2.0.1-py3-none-any.whl",
    "target komira//third_party/python:jinja2",
    "target komira//third_party/python:jinja2-3.1.6-py3-none-any.whl",
    "target komira//third_party/python:joblib-1.6.0-py3-none-any.whl",
    "target komira//third_party/python:joblib-cp314",
    "target komira//third_party/python:joblib-cp314t",
    "target komira//third_party/python:libgcc_15.3.0_linux-64.conda",
    "target komira//third_party/python:libstdcxx_15.3.0_linux-64.conda",
    "target komira//third_party/python:libzlib_1.3.1_linux-64.conda",
    "target komira//third_party/python:markupsafe",
    "target komira//third_party/python:markupsafe-3.0.4-cp313-cp313-macosx_11_0_arm64.whl",
    "target komira//third_party/python:markupsafe-3.0.4-cp313-cp313-manylinux2014_x86_64.manylinux_2_17_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:narwhals-2.26.0-py3-none-any.whl",
    "target komira//third_party/python:narwhals-cp314",
    "target komira//third_party/python:narwhals-cp314t",
    "target komira//third_party/python:native_libs",
    "target komira//third_party/python:numpy",
    "target komira//third_party/python:numpy-2.5.3-cp313-cp313-macosx_11_0_arm64.whl",
    "target komira//third_party/python:numpy-2.5.3-cp313-cp313-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:numpy-2.5.3-cp314-cp314-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:numpy-2.5.3-cp314-cp314t-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:numpy-cp314",
    "target komira//third_party/python:numpy-cp314t",
    "target komira//third_party/python:packaging",
    "target komira//third_party/python:packaging-26.4-py3-none-any.whl",
    "target komira//third_party/python:pandas",
    "target komira//third_party/python:pandas-3.0.6-cp313-cp313-macosx_11_0_arm64.whl",
    "target komira//third_party/python:pandas-3.0.6-cp313-cp313-manylinux_2_24_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:pandas-3.0.6-cp314-cp314-manylinux_2_24_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:pandas-3.0.6-cp314-cp314t-manylinux_2_24_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:pandas-cp314",
    "target komira//third_party/python:pandas-cp314t",
    "target komira//third_party/python:polars",
    "target komira//third_party/python:polars-1.44.2-py3-none-any.whl",
    "target komira//third_party/python:polars-runtime-32",
    "target komira//third_party/python:polars_runtime_32-1.44.2-cp310-abi3-macosx_11_0_arm64.whl",
    "target komira//third_party/python:polars_runtime_32-1.44.2-cp310-abi3-manylinux_2_17_x86_64.manylinux2014_x86_64.whl",
    "target komira//third_party/python:protobuf",
    "target komira//third_party/python:protobuf-7.36.2-cp310-abi3-macosx_10_9_universal2.whl",
    "target komira//third_party/python:protobuf-7.36.2-cp310-abi3-manylinux2014_x86_64.whl",
    "target komira//third_party/python:pyarrow",
    "target komira//third_party/python:pyarrow-25.0.1-cp313-cp313-macosx_12_0_arm64.whl",
    "target komira//third_party/python:pyarrow-25.0.1-cp313-cp313-manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:pyarrow-25.0.1-cp314-cp314-manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:pyarrow-25.0.1-cp314-cp314t-manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:pyarrow-cp314",
    "target komira//third_party/python:pyarrow-cp314t",
    "target komira//third_party/python:pygments",
    "target komira//third_party/python:pygments-2.21.0-py3-none-any.whl",
    "target komira//third_party/python:python-dateutil",
    "target komira//third_party/python:python-dateutil-cp314",
    "target komira//third_party/python:python-dateutil-cp314t",
    "target komira//third_party/python:python_dateutil-2.9.0.post0-py2.py3-none-any.whl",
    "target komira//third_party/python:requests",
    "target komira//third_party/python:requests-2.34.2-py3-none-any.whl",
    "target komira//third_party/python:roman-numerals",
    "target komira//third_party/python:roman_numerals-4.1.0-py3-none-any.whl",
    "target komira//third_party/python:scikit-learn-cp314",
    "target komira//third_party/python:scikit-learn-cp314t",
    "target komira//third_party/python:scikit_learn-1.9.1-cp314-cp314-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:scikit_learn-1.9.1-cp314-cp314t-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:scipy-1.18.1-cp314-cp314-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:scipy-1.18.1-cp314-cp314t-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
    "target komira//third_party/python:scipy-cp314",
    "target komira//third_party/python:scipy-cp314t",
    "target komira//third_party/python:six",
    "target komira//third_party/python:six-1.17.0-py2.py3-none-any.whl",
    "target komira//third_party/python:six-cp314",
    "target komira//third_party/python:six-cp314t",
    "target komira//third_party/python:snowballstemmer",
    "target komira//third_party/python:snowballstemmer-3.1.1-py3-none-any.whl",
    "target komira//third_party/python:sphinx",
    "target komira//third_party/python:sphinx-9.2.0-py3-none-any.whl",
    "target komira//third_party/python:sphinxcontrib-applehelp",
    "target komira//third_party/python:sphinxcontrib-devhelp",
    "target komira//third_party/python:sphinxcontrib-htmlhelp",
    "target komira//third_party/python:sphinxcontrib-jsmath",
    "target komira//third_party/python:sphinxcontrib-qthelp",
    "target komira//third_party/python:sphinxcontrib-serializinghtml",
    "target komira//third_party/python:sphinxcontrib_applehelp-2.0.0-py3-none-any.whl",
    "target komira//third_party/python:sphinxcontrib_devhelp-2.0.0-py3-none-any.whl",
    "target komira//third_party/python:sphinxcontrib_htmlhelp-2.1.0-py3-none-any.whl",
    "target komira//third_party/python:sphinxcontrib_jsmath-2.0.0-py3-none-any.whl",
    "target komira//third_party/python:sphinxcontrib_qthelp-2.0.0-py3-none-any.whl",
    "target komira//third_party/python:sphinxcontrib_serializinghtml-2.0.0-py3-none-any.whl",
    "target komira//third_party/python:threadpoolctl-3.7.0-py3-none-any.whl",
    "target komira//third_party/python:threadpoolctl-cp314",
    "target komira//third_party/python:threadpoolctl-cp314t",
    "target komira//third_party/python:typing-extensions",
    "target komira//third_party/python:typing_extensions-4.16.0-py3-none-any.whl",
    "target komira//third_party/python:tzdata",
    "target komira//third_party/python:tzdata-2026.5-py2.py3-none-any.whl",
    "target komira//third_party/python:tzdata-cp314",
    "target komira//third_party/python:tzdata-cp314t",
    "target komira//third_party/python:urllib3",
    "target komira//third_party/python:urllib3-2.8.0-py3-none-any.whl",

    # The CPython peer of the TLS interop tests.
    "file src/tests/e2e/komira_tls_interop_e2e/cpython_peer.py",
    "target komira//src/tests/e2e/komira_tls_interop_e2e:test_cpython_client_vs_komira_server",
    "target komira//src/tests/e2e/komira_tls_interop_e2e:test_komira_client_refuses_cpython_server",
    "target komira//src/tests/e2e/komira_tls_interop_e2e:test_komira_client_vs_cpython_server",

    # The fixture generators of a foreign (pyarrow) writer.
    "file src/arrow_ipc/tests/fixtures/arrow_ipc/gen_fixtures.py",
    "file src/arrow_ipc/tests/fixtures/arrow_ipc/gen_pyarrow_interop_fixtures.py",
    "file src/parquet_codec/tests/fixtures/parquet/gen_pyarrow_fixtures.py",
    "file src/tests/e2e/komira_formats_e2e/tests/fixtures/orc/gen_pyarrow_orc_fixtures.py",
]
