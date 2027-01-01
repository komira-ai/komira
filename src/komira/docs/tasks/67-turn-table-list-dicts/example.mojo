from komira import Result, col, scan_csv


def to_dicts(result: Result) raises -> List[Dict[String, String]]:
    """One dict per row of `result`, from column name to the cell's text.
    Every column of `result` is a string column: a Mojo Dict holds values of
    one type, so the frame casts its columns to text first."""
    ref table = result.table()
    var names = result.column_names()
    var rows = List[Dict[String, String]]()
    for row in range(table.num_rows()):
        var d = Dict[String, String]()
        for c in range(len(names)):
            d[names[c]] = table.value_str(c, row)
        rows.append(d^)
    return rows^


def show(d: Dict[String, String], names: List[String]) raises -> String:
    """`d` written as {name: value, ...}, its keys in the order of `names`."""
    var parts = List[String]()
    for name in names:
        parts.append(name + ": " + d[name])
    return "{" + ", ".join(parts) + "}"


def main() raises:
    with open("people.csv", "w") as f:
        f.write("id,name,city\n1,Ana,Oslo\n2,Bo,Lima\n3,Cy,Oslo\n")
    var people = scan_csv("people.csv")

    # collect() runs the frame; every column is cast to text, so each row is
    # a Dict[String, String].
    var text = people.select(col("id").cast("string"), col("name"), col("city")).sort("id").collect()
    var names = text.column_names()
    var rows = to_dicts(text)
    print(len(rows), "rows")
    for ref d in rows:
        print(show(d, names))

    # A value by row and column name.
    print(rows[1]["name"], "lives in", rows[1]["city"])

    # The other shape: one list per column.
    var columns = Dict[String, List[String]]()
    ref table = text.table()
    for c in range(len(names)):
        var values = List[String]()
        for row in range(table.num_rows()):
            values.append(table.value_str(c, row))
        columns[names[c]] = values^
    for name in names:
        print(name + ":", ", ".join(columns[name]))

    # Typed values, without the cast: read each cell with the reader of its
    # column's type, here an Int for id.
    var typed = people.sort("id").collect()
    ref cells = typed.table()
    for row in range(cells.num_rows()):
        var id = Int(cells.value_i64(0, row))
        print(id * 10, cells.value_str(1, row))
