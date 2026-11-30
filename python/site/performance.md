# Performance: pandas, polars and komira

The same five tasks, each written three times, in pandas, in polars and in komira, over the same input. The numbers are the last recorded run, shown as they were measured.

## The method

- **The tasks** are common examples: read a CSV file, filter rows, group by a column and sum another, join two tables on a key, and write Parquet.
- **The input is made by the benchmark.** A deterministic generator writes it at the size the table's header states, so nothing is downloaded and every run reads the same bytes.
- **The answers are checked before anything is timed.** For each task the three answers must be equal; a task whose answers differ fails the run and no results are written, so a speed is shown only for tasks whose three answers are the same.
- **The benchmark is a program, not a test.** It is built on request and never in a pull request's check. It installs the built komira wheel and the pinned pandas and polars into one empty environment, and times each task a fixed number of times.
- **The table gives** the median, the least and the greatest time of those runs, in milliseconds, with the machine and the versions of the run.
- **To run it again**, build the target below. It writes the same table for your machine.

## What the table does not say

The page claims no more than its table shows. It names the tasks where komira is slower as plainly as those where it is faster. pandas and polars are open source, and both are called by their names.
