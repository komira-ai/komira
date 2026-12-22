# Prints the place the entry library reads: the program's build setting,
# seen from inside a precompiled package.
from runs_on_entry.place import place


def main():
    print(place())
