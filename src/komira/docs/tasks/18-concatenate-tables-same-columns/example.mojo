import komira
from komira import col, concat, lit, scan_csv


def main() raises:
    # Two months of orders, one file each, with the same columns.
    with open("jan.csv", "w") as f:
        f.write("id,name,amt\n1,Ana,9.5\n2,Bo,7.0\n")
    with open("feb.csv", "w") as f:
        f.write("id,name,amt\n3,Cy,4.25\n4,Di,\n")
    var jan = scan_csv("jan.csv")
    var feb = scan_csv("feb.csv")

    # concat puts the rows of one frame after the rows of the other. A frame
    # is not copied implicitly, so the list holds copies of frames used again.
    print(concat([jan.copy(), feb.copy()]).sort("id").collect())

    # Tag each row with the table it came from: a constant column on each
    # frame, put first.
    var tagged = concat(
        [
            jan.with_columns(lit("jan").alias("month")).select("month", "id", "name", "amt"),
            feb.with_columns(lit("feb").alias("month")).select("month", "id", "name", "amt"),
        ]
    )
    print(tagged.sort("id").collect())

    # concat keeps every row; unique() drops the rows that repeat. Here a file
    # is stacked on itself.
    var twice = concat([jan.copy(), jan.copy()])
    print(twice.select(komira.len().alias("union_all_rows")).collect())
    print(twice.unique().select(komira.len().alias("unique_rows")).collect())

    # Frames whose columns differ are refused when the stack is collected.
    var code = String("")
    try:
        _ = concat([jan.copy(), feb.select("id", "name")]).collect()
    except e:
        code = e.code.value()
    print(code)
