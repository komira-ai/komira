"""The pure parts of the site comparison (run.py): the task list, the
canonical form of an answer, the check that two answers are equal, the
statistics of the timings and the text of results.tsv.

A task's answer is a pyarrow Table. `canonical` gives it integer columns as
int64 (a decimal of scale 0 too, which is what SQL's SUM of integers
answers), float columns as float64 and text columns as string, and sorts the
rows by every column, so that two libraries' answers are equal exactly when
the tables are equal. Nothing here reads a clock.
"""

import datetime

import pyarrow as pa
import pyarrow.compute as pc

TASKS = ["read_csv", "filter", "group_by_sum", "join", "write_parquet"]
LIBRARIES = ["komira", "pandas", "polars"]

# The header lines of results.tsv, in this order, and its column line.
KEYS = ["cpu", "cores", "memory", "os", "python", "komira", "pandas", "polars", "rows", "date"]
COLUMNS = ["task", "library", "median_ms", "min_ms", "max_ms", "runs"]


def canonical(table):
    """`table` with int64, float64 and string columns, rows sorted by every column."""
    columns = {}
    for field in table.schema:
        column = table.column(field.name)
        t = field.type
        if pa.types.is_integer(t) or (pa.types.is_decimal(t) and t.scale == 0):
            column = column.cast(pa.int64())
        elif pa.types.is_floating(t):
            column = column.cast(pa.float64())
        elif pa.types.is_string(t) or pa.types.is_large_string(t):
            column = column.cast(pa.string())
        else:
            raise TypeError("column " + field.name + " has the type " + str(t) + ", which a comparison does not take")
        columns[field.name] = column
    out = pa.table(columns)
    keys = [(name, "ascending") for name in out.column_names]
    return out.take(pc.sort_indices(out, sort_keys=keys))


def difference(expected, got):
    """The first way in which the canonical tables differ, or None when equal."""
    if expected.column_names != got.column_names:
        return "columns " + str(got.column_names) + " are not " + str(expected.column_names)
    if expected.schema.types != got.schema.types:
        return "types " + str([str(t) for t in got.schema.types]) + " are not " + str([str(t) for t in expected.schema.types])
    if expected.num_rows != got.num_rows:
        return str(got.num_rows) + " rows are not " + str(expected.num_rows)
    if expected.equals(got):
        return None
    rows = zip(zip(*[c.to_pylist() for c in expected.columns]), zip(*[c.to_pylist() for c in got.columns]))
    i, (want, have) = next((i, r) for i, r in enumerate(rows) if r[0] != r[1])
    return "sorted row " + str(i) + " is " + str(have) + ", not " + str(want)


def check_equal(task, library, expected, got):
    """Raises AssertionError naming the task and the library when `got`, the
    answer of `library`, is not the canonical table `expected` of komira."""
    reason = difference(expected, canonical(got))
    if reason is not None:
        raise AssertionError(task + ": " + library + " differs from komira: " + reason)


def median(values):
    """The median of a list of numbers: the middle one, or the mean of the two middle ones."""
    s = sorted(values)
    n = len(s)
    if n == 0:
        raise ValueError("no timings")
    mid = n // 2
    return s[mid] if n % 2 else (s[mid - 1] + s[mid]) / 2


def summary(task, library, seconds):
    """The results.tsv line of the timings `seconds` (one per run) of one task and library."""
    ms = [x * 1000 for x in seconds]
    cells = [task, library, "%.1f" % median(ms), "%.1f" % min(ms), "%.1f" % max(ms), str(len(ms))]
    return "\t".join(cells)


def model_name(cpuinfo):
    """The first `model name` of the text of /proc/cpuinfo."""
    for line in cpuinfo.splitlines():
        key, _, value = line.partition(":")
        if key.strip() == "model name":
            return value.strip()
    raise ValueError("cpuinfo has no model name")


def core_count(cpuinfo):
    """The number of `processor` entries of the text of /proc/cpuinfo."""
    n = sum(1 for line in cpuinfo.splitlines() if line.partition(":")[0].strip() == "processor")
    if n == 0:
        raise ValueError("cpuinfo has no processor")
    return n


def memory_text(meminfo):
    """The `MemTotal` of the text of /proc/meminfo, as GiB with one decimal."""
    for line in meminfo.splitlines():
        key, _, value = line.partition(":")
        if key == "MemTotal":
            fields = value.split()
            if len(fields) != 2 or fields[1] != "kB" or not fields[0].isdigit():
                raise ValueError("MemTotal is not a number of kB: " + value.strip())
            return "%.1f GiB" % (int(fields[0]) / (1024 * 1024))
    raise ValueError("meminfo has no MemTotal")


def results_text(header, lines, tasks=TASKS):
    """The text of results.tsv: `# key: value` for each of KEYS in order (a
    missing or unknown key is a KeyError), the column line, then `lines`, which
    must hold one line for each task and library, in the order of TASKS and
    LIBRARIES (of `tasks`, the tasks every library can do)."""
    for key in header:
        if key not in KEYS:
            raise KeyError("the header has the unknown key " + key)
    for key in KEYS:
        if key not in header:
            raise KeyError("the header has no key " + key)
    out = ["# " + key + ": " + str(header[key]) for key in KEYS]
    try:
        datetime.date.fromisoformat(str(header["date"]))
    except ValueError:
        raise ValueError("the date " + str(header["date"]) + " is not YYYY-MM-DD") from None
    out.append("\t".join(COLUMNS))
    want = [t + "\t" + lib for t in tasks for lib in LIBRARIES]
    have = ["\t".join(line.split("\t")[:2]) for line in lines]
    if have != want:
        raise ValueError("the lines are for " + str(have) + ", not for " + str(want))
    return "\n".join(out + list(lines)) + "\n"
