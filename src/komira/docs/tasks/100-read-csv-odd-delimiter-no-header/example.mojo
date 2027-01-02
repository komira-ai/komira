from komira import scan_csv


def main() raises:
    # A pipe-separated file and a semicolon-separated one, each with a header line.
    with open("orders.psv", "w") as f:
        f.write("id|name|qty\n1|Ana|3\n2|Bo|5\n")
    with open("orders_eu.csv", "w") as f:
        f.write("id;name;qty\n3;Cy;7\n4;Di;2\n")

    # separator= is the character between the cells, one ASCII character.
    print(scan_csv("orders.psv", separator="|").sort("id").collect())
    print(scan_csv("orders_eu.csv", separator=";").sort("id").collect())

    # No header line: every line is a row, and the engine names the columns
    # column0, column1, ... A quoted cell keeps its comma.
    with open("scores.csv", "w") as f:
        f.write('1,Ana,3\n2,"Bo, Jr.",5\n')
    print(scan_csv("scores.csv", has_header=False).sort("column0").collect())

    # A note line above the header: scan_csv has no option to skip lines
    # yet, so the program writes the file again without its first line and
    # reads that.
    with open("notes.csv", "w") as f:
        f.write("exported by the till\nid,name,qty\n5,Ed,1\n6,Flo,4\n")
    var text: String
    with open("notes.csv", "r") as f:
        text = f.read()
    var header = text.find("\n").value()
    with open("notes_body.csv", "w") as f:
        f.write(String(text[byte = header + 1 :]))
    print(scan_csv("notes_body.csv").sort("id").collect())
