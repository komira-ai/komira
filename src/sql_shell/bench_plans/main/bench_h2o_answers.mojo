# The h2o answers program: it forwards to bench_plans.run_h2o_answers.
from std.sys import argv, exit

from bench_plans import run_h2o_answers


def main():
    var all = argv()
    var args = List[String]()
    for i in range(1, len(all)):
        args.append(String(all[i]))
    try:
        print(run_h2o_answers(args))
    except e:
        print("bench_h2o_answers: " + String(e))
        exit(2)
