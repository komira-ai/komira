"""The machine a part of the benchmark ran on, read from the files Linux
keeps under /proc and /sys, the container's /etc/os-release, and the file
system of the working directory.

`probe(root, cwd, affinity, statvfs, uname)` reads them below `root` ("/"
on a real machine; a test gives a directory of its own), with `affinity`
the CPUs this process may run on (`os.sched_getaffinity(0)`), and returns a
dict:

- `cpu_model`: the first `model name` of /proc/cpuinfo (`""` when it has
  none); `logical_cpus`: its `processor` entries; `physical_cores`: its
  distinct (`physical id`, `core id`) pairs (`null` when it names none);
- `affinity_cpus`: `len(affinity)`; `cgroup_cpu_max`: the line of
  /sys/fs/cgroup/cpu.max (`null` when the file is not there);
  `threads`: `available_threads(...)` of those two;
- `mem_total_bytes`, `mem_available_bytes`: /proc/meminfo's `MemTotal` and
  `MemAvailable`; `cgroup_memory_max`: /sys/fs/cgroup/memory.max (`null`
  when not there);
- `disk`: the working directory's file system: `fstype` and `source` of
  the mount /proc/self/mountinfo names for it (the longest mount point that
  holds it), and `total_bytes` and `free_bytes` from `statvfs`;
- `os`: `PRETTY_NAME` of /etc/os-release (`""` when it has none), and
  `kernel`: the release `uname` gives;
- `loadavg`: the first three fields of /proc/loadavg, as floats.

A file that is not there leaves its fields `null`; nothing here raises for a
missing file. `stable(m)` is the part of a probe that names the machine
(not its free memory, load or free disk), which results.py compares across
the parts of a run.
"""

import math
import os

_STABLE = (
    "affinity_cpus",
    "cgroup_cpu_max",
    "cgroup_memory_max",
    "cpu_model",
    "kernel",
    "logical_cpus",
    "mem_total_bytes",
    "os",
    "physical_cores",
    "threads",
)


def _read(root, rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def cpuinfo(text):
    """(`cpu_model`, `logical_cpus`, `physical_cores`) of a /proc/cpuinfo
    text."""
    model = ""
    logical = 0
    cores = set()
    phys = core = None
    for line in (text or "").splitlines() + [""]:
        if not line.strip():
            if phys is not None and core is not None:
                cores.add((phys, core))
            phys = core = None
            continue
        key, _, value = line.partition(":")
        key, value = key.strip(), value.strip()
        if key == "processor":
            logical += 1
        elif key == "model name" and not model:
            model = value
        elif key == "physical id":
            phys = value
        elif key == "core id":
            core = value
    return model, logical, (len(cores) or None)


def meminfo(text):
    """{field: bytes} of the `kB` lines of a /proc/meminfo text."""
    out = {}
    for line in (text or "").splitlines():
        key, _, value = line.partition(":")
        parts = value.split()
        if len(parts) == 2 and parts[1] == "kB" and parts[0].isdigit():
            out[key.strip()] = int(parts[0]) * 1024
    return out


def available_threads(affinity_cpus, cpu_max):
    """The worker threads the CPUs allow: `affinity_cpus`, or fewer when the
    cgroup's `cpu.max` (`<quota> <period>`, or `max <period>`) gives this
    group less CPU time (its quota over its period, rounded up), and at
    least 1."""
    n = affinity_cpus
    parts = (cpu_max or "").split()
    if len(parts) == 2 and parts[0] != "max" and parts[0].isdigit() and parts[1].isdigit() and int(parts[1]) > 0:
        n = min(n, math.ceil(int(parts[0]) / int(parts[1])))
    return max(1, n)


def mount_of(mountinfo, path):
    """(`fstype`, `source`) of the mount of /proc/self/mountinfo text that
    holds `path` (the longest mount point that is `path` or above it), or
    (None, None)."""
    best = None
    for line in (mountinfo or "").splitlines():
        left, sep, right = line.partition(" - ")
        fields = left.split()
        tail = right.split()
        if not sep or len(fields) < 5 or len(tail) < 2:
            continue
        point = fields[4].replace("\\040", " ")
        inside = path == point or path.startswith(point.rstrip("/") + "/")
        if inside and (best is None or len(point) > len(best[0])):
            best = (point, tail[0], tail[1])
    return (best[1], best[2]) if best else (None, None)


def os_name(text):
    """`PRETTY_NAME` of an os-release text, unquoted, or ""."""
    for line in (text or "").splitlines():
        key, _, value = line.partition("=")
        if key.strip() == "PRETTY_NAME":
            return value.strip().strip('"')
    return ""


def loadavg(text):
    """The three load averages of a /proc/loadavg text, or None."""
    parts = (text or "").split()
    try:
        return [float(p) for p in parts[:3]] if len(parts) >= 3 else None
    except ValueError:
        return None


def current_loadavg(root="/"):
    """The load averages of this machine now (`loadavg` of /proc/loadavg)."""
    return loadavg(_read(root, "proc/loadavg"))


def probe(root="/", cwd=".", affinity=None, statvfs=os.statvfs, uname=os.uname):
    """The machine, read below `root` (the module's doc lists the fields)."""
    if affinity is None:
        affinity = os.sched_getaffinity(0)
    model, logical, cores = cpuinfo(_read(root, "proc/cpuinfo"))
    mem = meminfo(_read(root, "proc/meminfo"))
    cpu_max = _read(root, "sys/fs/cgroup/cpu.max")
    memory_max = _read(root, "sys/fs/cgroup/memory.max")
    where = os.path.realpath(cwd)
    fstype, source = mount_of(_read(root, "proc/self/mountinfo"), where)
    vfs = statvfs(where)
    return {
        "affinity_cpus": len(affinity),
        "cgroup_cpu_max": cpu_max.strip() if cpu_max is not None else None,
        "cgroup_memory_max": memory_max.strip() if memory_max is not None else None,
        "cpu_model": model,
        "disk": {
            "free_bytes": vfs.f_bavail * vfs.f_frsize,
            "fstype": fstype,
            "source": source,
            "total_bytes": vfs.f_blocks * vfs.f_frsize,
        },
        "kernel": uname().release,
        "loadavg": loadavg(_read(root, "proc/loadavg")),
        "logical_cpus": logical,
        "mem_available_bytes": mem.get("MemAvailable"),
        "mem_total_bytes": mem.get("MemTotal"),
        "os": os_name(_read(root, "etc/os-release")),
        "physical_cores": cores,
        "threads": available_threads(len(affinity), cpu_max),
    }


def stable(m):
    """The fields of the probe `m` that name the machine."""
    return {k: m[k] for k in _STABLE}
