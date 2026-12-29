"""`bench_plans`: the stored plans of the benchmark corpus, and the h2o data and
DuckDB's answers they are held to, as build actions on the farm.

Two actions:

  1. `bench_plan_writer` (bench_plans/main/bench_plan_writer.mojo) reads the
     footers of the staged TPC-H scale factor 1 files and writes, under one
     output directory, `plans/` (the plan of every query of the corpus the SQL
     library plans, and `plans.tsv`, the index that also lists each refusal) and
     `data/` (the tiny h2o files it generates), and `arm_plans/` (three small
     plans of their own, for the stored-plan arm's tests). Nothing is run and no
     engine or libkomira is used.
  2. `bench_h2o_answers` (bench_plans/main/bench_h2o_answers.mojo) runs the h2o
     queries in the pinned DuckDB over those h2o files and records their
     answers, in the reference format of bench_duckdb.

Sub-targets, for a test that consumes them:

  [arm_plans]        the directory of the three small plans of the stored-plan arm's tests
  [plans]            the directory of plans
  [data]             the directory holding `h2o/<file>.parquet`
  [h2o_answers.txt]  DuckDB's recorded answers to the h2o queries over [data]

The default output is the directory `plans`. Nothing reads an environment
variable but the actions' fixed `LC_ALL`, `TZ` and library path; every setting
is a flag.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/mojo:providers.bzl", "MojoRunnableInfo")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/sql:defs.bzl", "DuckdbInfo")

def _impl(ctx):
    dist = ctx.attrs._duckdb[DuckdbInfo]
    writer = ctx.attrs.writer[MojoRunnableInfo]
    answers = ctx.attrs.answers[MojoRunnableInfo]

    out = ctx.actions.declare_output("out", dir = True)
    ctx.actions.run(
        cmd_args(
            writer.command,
            "--tpch-data",
            ctx.attrs.tpch_data,
            "--out",
            out.as_output(),
        ),
        category = "bench_plan_writer",
    )

    recorded = ctx.actions.declare_output("h2o_answers.txt")
    ctx.actions.run(
        cmd_args(
            answers.command,
            "--duckdb",
            dist.binary,
            "--data-dir",
            out.project("data"),
            "--out",
            recorded.as_output(),
        ),
        env = {
            "LC_ALL": "C",
            "LD_LIBRARY_PATH": cmd_args(dist.native_libs, format = "{}/lib"),
            "TZ": "UTC",
        },
        category = "bench_h2o_answers",
    )
    return [DefaultInfo(
        default_output = out.project("plans"),
        sub_targets = {
            "arm_plans": [DefaultInfo(default_output = out.project("arm_plans"))],
            "data": [DefaultInfo(default_output = out.project("data"))],
            "h2o_answers.txt": [DefaultInfo(default_output = recorded)],
            "plans": [DefaultInfo(default_output = out.project("plans"))],
        },
    )]

_bench_plans = rule(
    impl = _impl,
    doc = "Plans every query of the benchmark corpus with the SQL library (`writer`), generates the tiny h2o data, and records DuckDB's answers to the h2o queries over it (`answers`).",
    attrs = {
        "answers": attrs.exec_dep(providers = [MojoRunnableInfo]),
        "tpch_data": attrs.source(),
        "writer": attrs.exec_dep(providers = [MojoRunnableInfo]),
        "_duckdb": attrs.exec_dep(providers = [DuckdbInfo], default = "komira//third_party/duckdb:duckdb"),
    },
)

def _bench_plans_macro(**kwargs):
    # The pinned DuckDB is linux x86_64.
    if "exec_compatible_with" not in kwargs:
        kwargs["exec_compatible_with"] = LINUX_X86_64
    _bench_plans(**kwargs)

bench_plans = declares_docs(_bench_plans_macro)
