# Refused: a program that calls run is built with no build setting.
from async_rt.runtime.runtime_trait import Runtime

from app_entry import Program, run


struct Tool(Program):
    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        _ = rt


def main() raises:
    run(Tool())
