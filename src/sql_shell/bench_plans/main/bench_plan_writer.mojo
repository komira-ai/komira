# The plan writer program: it forwards to bench_plans.run_plan_writer.
from std.sys import argv, exit

from bench_plans import run_plan_writer


def main():
    var all = argv()
    var args = List[String]()
    for i in range(1, len(all)):
        args.append(String(all[i]))
    try:
        print(run_plan_writer(args))
    except e:
        print("bench_plan_writer: " + String(e))
        exit(2)
