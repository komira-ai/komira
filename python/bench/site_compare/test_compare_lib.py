"""The cases of compare_lib (python/bench/site_compare), with no clock and no komira.

- canonical gives int64, float64 and string columns (a decimal of scale 0 is an
  integer), sorts the rows by every column, and refuses another type by name.
- check_equal accepts equal answers whatever their row order and integer width,
  and raises AssertionError naming the task and the library for a different
  column list, type, row count, or value.
- median, summary: the middle value, the mean of the two middle ones, milliseconds
  with one decimal; no timings are refused.
- model_name, core_count, memory_text read /proc text and refuse text without the field.
- results_text writes the header keys in order, the column line and the lines,
  and refuses an unknown or missing key, a bad date and lines out of the task order.
"""

import decimal
import os
import sys
import unittest

import pyarrow as pa

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import compare_lib as c  # noqa: E402


def t(**cols):
    return pa.table(cols)


class Canonical(unittest.TestCase):
    def test_types_and_order(self):
        table = t(
            a=pa.array([2, 1, 2], pa.int32()),
            b=pa.array(["y", "x", "x"], pa.large_string()),
            f=pa.array([1.5, 2.5, 0.5], pa.float32()),
            d=pa.array([decimal.Decimal(7), decimal.Decimal(8), decimal.Decimal(9)], pa.decimal128(38, 0)),
        )
        got = c.canonical(table)
        self.assertEqual([str(x) for x in got.schema.types], ["int64", "string", "double", "int64"])
        self.assertEqual(got.column("a").to_pylist(), [1, 2, 2])
        self.assertEqual(got.column("b").to_pylist(), ["x", "x", "y"])

    def test_refuses_other_type(self):
        with self.assertRaises(TypeError) as e:
            c.canonical(t(x=pa.array([decimal.Decimal("1.5")], pa.decimal128(10, 1))))
        self.assertEqual(str(e.exception), "column x has the type decimal128(10, 1), which a comparison does not take")


class CheckEqual(unittest.TestCase):
    def setUp(self):
        self.expected = c.canonical(t(a=[1, 2], b=["x", "y"]))

    def fail(self, got):
        with self.assertRaises(AssertionError) as e:
            c.check_equal("join", "pandas", self.expected, got)
        return str(e.exception)

    def test_equal_in_any_order_and_width(self):
        c.check_equal("join", "polars", self.expected, t(b=["y", "x"], a=pa.array([2, 1], pa.int32())).select(["a", "b"]))

    def test_columns(self):
        self.assertEqual(self.fail(t(a=[1, 2], c=["x", "y"])), "join: pandas differs from komira: columns ['a', 'c'] are not ['a', 'b']")

    def test_types(self):
        self.assertEqual(
            self.fail(t(a=[1.0, 2.0], b=["x", "y"])),
            "join: pandas differs from komira: types ['double', 'string'] are not ['int64', 'string']",
        )

    def test_rows(self):
        self.assertEqual(self.fail(t(a=[1], b=["x"])), "join: pandas differs from komira: 1 rows are not 2")

    def test_value(self):
        self.assertEqual(
            self.fail(t(a=[1, 2], b=["x", "z"])),
            "join: pandas differs from komira: sorted row 1 is (2, 'z'), not (2, 'y')",
        )

    def test_nan(self):
        want = c.canonical(t(f=[float("nan")]))
        with self.assertRaises(AssertionError) as e:
            c.check_equal("filter", "polars", want, t(f=[float("nan")]))
        self.assertEqual(str(e.exception), "filter: polars differs from komira: sorted row 0 is (nan,), not (nan,)")


class Statistics(unittest.TestCase):
    def test_median(self):
        self.assertEqual(c.median([3, 1, 2]), 2)
        self.assertEqual(c.median([4, 1, 2, 3]), 2.5)
        with self.assertRaises(ValueError) as e:
            c.median([])
        self.assertEqual(str(e.exception), "no timings")

    def test_summary(self):
        self.assertEqual(c.summary("filter", "komira", [0.003, 0.001, 0.0025]), "filter\tkomira\t2.5\t1.0\t3.0\t3")


class Machine(unittest.TestCase):
    def test_cpuinfo(self):
        text = "processor\t: 0\nmodel name\t: Some CPU @ 3.0GHz\nprocessor\t: 1\nmodel name\t: Some CPU @ 3.0GHz\n"
        self.assertEqual(c.model_name(text), "Some CPU @ 3.0GHz")
        self.assertEqual(c.core_count(text), 2)
        with self.assertRaises(ValueError) as e:
            c.model_name("processor\t: 0\n")
        self.assertEqual(str(e.exception), "cpuinfo has no model name")
        with self.assertRaises(ValueError) as e:
            c.core_count("model name\t: x\n")
        self.assertEqual(str(e.exception), "cpuinfo has no processor")

    def test_meminfo(self):
        self.assertEqual(c.memory_text("MemFree: 1 kB\nMemTotal:       16777216 kB\n"), "16.0 GiB")
        with self.assertRaises(ValueError) as e:
            c.memory_text("MemFree: 1 kB\n")
        self.assertEqual(str(e.exception), "meminfo has no MemTotal")
        with self.assertRaises(ValueError) as e:
            c.memory_text("MemTotal: 12 MB\n")
        self.assertEqual(str(e.exception), "MemTotal is not a number of kB: 12 MB")


HEADER = {
    "cpu": "Some CPU",
    "cores": 8,
    "memory": "16.0 GiB",
    "os": "Linux-x",
    "python": "3.13.16",
    "komira": "1.0.0",
    "pandas": "3.0.6",
    "polars": "1.44.2",
    "rows": 5000000,
    "date": "2026-11-29",
}


def lines(tasks=c.TASKS):
    return [t_ + "\t" + lib + "\t1.0\t1.0\t1.0\t5" for t_ in tasks for lib in c.LIBRARIES]


class Results(unittest.TestCase):
    def test_text(self):
        text = c.results_text(HEADER, lines())
        want = (
            "# cpu: Some CPU\n# cores: 8\n# memory: 16.0 GiB\n# os: Linux-x\n# python: 3.13.16\n"
            "# komira: 1.0.0\n# pandas: 3.0.6\n# polars: 1.44.2\n# rows: 5000000\n# date: 2026-11-29\n"
            "task\tlibrary\tmedian_ms\tmin_ms\tmax_ms\truns\n"
        )
        self.assertTrue(text.startswith(want))
        self.assertEqual(len(text.splitlines()), 11 + 15)
        self.assertTrue(text.endswith("write_parquet\tpolars\t1.0\t1.0\t1.0\t5\n"))

    def test_a_task_left_out(self):
        tasks = ["read_csv", "join"]
        self.assertEqual(len(c.results_text(HEADER, lines(tasks), tasks).splitlines()), 11 + 6)

    def test_unknown_key(self):
        with self.assertRaises(KeyError) as e:
            c.results_text(dict(HEADER, gpu="x"), lines())
        self.assertEqual(e.exception.args[0], "the header has the unknown key gpu")

    def test_missing_key(self):
        bad = dict(HEADER)
        del bad["rows"]
        with self.assertRaises(KeyError) as e:
            c.results_text(bad, lines())
        self.assertEqual(e.exception.args[0], "the header has no key rows")

    def test_bad_date(self):
        with self.assertRaises(ValueError) as e:
            c.results_text(dict(HEADER, date="29/11/2026"), lines())
        self.assertEqual(str(e.exception), "the date 29/11/2026 is not YYYY-MM-DD")

    def test_lines_out_of_order(self):
        with self.assertRaises(ValueError) as e:
            c.results_text(HEADER, list(reversed(lines())))
        self.assertTrue(str(e.exception).startswith("the lines are for ['write_parquet\\tpolars'"))


if __name__ == "__main__":
    unittest.main()
