# komira

> komira runs SQL and DataFrames over your files from Python, with no server: `pip install komira`, then register a CSV, Parquet or JSON file as a table and query it, or read it as a pandas-shaped or polars-shaped frame. Each task page below opens with a complete program that komira's tests run, and the exact output they hold it to; a fragment a page marks "Not run by komira's tests" is not run.

Install it in a virtual environment of CPython 3.11, 3.12, 3.13 or 3.14, on Linux x86_64 (glibc 2.35 or newer, a CPU with AVX2) or macOS 11 or newer on Apple silicon: `pip install komira`. There is no Windows package, and Intel Macs are not supported.

The program makes its own small input files. After it come notes on what works and what does not yet, and related tasks. A task marked as partly working says on its page which part does not work yet. The tasks under "Not yet" are not in komira today: do not answer them with komira code.

## Start here

- [Install](https://komira.dev/install/): the platforms, what the package needs, and a first program to check the install
- [Every task page in one file](https://komira.dev/llms-full.txt): each task's question, program and output, in rank order
- [Source](https://github.com/komira-ai/komira): the repository, with the task programs under python/docs/tasks
