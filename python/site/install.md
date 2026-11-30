# Install komira

komira is the package `komira` on PyPI. Install it into a virtual environment, then run one program to see that it works.

## Install and check

1. Make a virtual environment and install komira:

   ```sh
   python3 -m venv .venv
   . .venv/bin/activate
   pip install komira
   ```

2. Save the SQL program of See it work as `example.py`.
3. Run `python example.py`. It prints exactly the output shown under it.

see-it-work: sql

## What it needs

| | |
|---|---|
| Platform | Linux on x86_64, or macOS 11 or newer on Apple silicon (arm64). Intel Macs are not supported. |
| Python | CPython 3.11, 3.12, 3.13 or 3.14. |
| C library | On Linux, glibc 2.35 or newer, for example Ubuntu 22.04 or newer. `ldd --version` prints yours. |
| CPU | On Linux, a CPU with AVX2, BMI2 and FMA (x86-64-v3). `grep -c avx2 /proc/cpuinfo` prints 0 without AVX2. |

The wheel carries the engine and its native libraries. `pip install komira` also installs pyarrow and protobuf.

## If pip finds no package

`pip` says `No matching distribution found for komira` when it has no wheel for the machine. Check `python --version` (3.11 or newer), `uname -m` (`x86_64` on Linux, `arm64` on macOS) and, on Linux, `ldd --version` (2.35 or newer). An old `pip` may not know the Linux wheel's tag: run `pip install --upgrade pip` and try again.

The [release notes](https://komira.dev/releases/) list what changed in each version. The [full install guide](https://github.com/komira-ai/komira/blob/main/docs/install.md) has the rest, including what does not work yet.
