# The example of README.md, run as a test: the test is the body of its ```mojo
# block, and its imports are the block's.
#
# What the test proves:
# - test_the_statistics_of_the_readme: the median and quartiles of four samples,
#   the minimum, the maximum, a sorted copy that leaves its argument as it was,
#   and when the page-fault counts of a warm-up have settled.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from bench_q6_phases.stats import faults_settled, maximum, median, minimum, quantile, sorted_copy


def test_the_statistics_of_the_readme() raises:
    var runs = List[Int]()
    runs.append(40)
    runs.append(10)
    runs.append(30)
    runs.append(20)
    assert_equal(median(runs), 25.0)
    assert_equal(quantile(runs, 0.25), 17.5)
    assert_equal(quantile(runs, 0.75), 32.5)
    assert_equal(minimum(runs), 10)
    assert_equal(maximum(runs), 40)
    var ordered = sorted_copy(runs)
    assert_equal(ordered[0], 10)
    assert_equal(runs[0], 40)

    var faults = List[Int]()
    faults.append(10000)
    faults.append(900)
    assert_false(faults_settled(faults))
    faults.append(880)
    assert_true(faults_settled(faults))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
