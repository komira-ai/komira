from komira import col, scan_csv


def main() raises:
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,region,amount\n1,Ana,east,120\n2,Bo,west,80\n3,Ana,east,45\n4,Cy,north,200\n5,Bo,west,150\n")

    # collect() runs the frame, and its answer is a Result, which prints as a
    # table.
    var big = scan_csv("orders.csv").filter(col("amount") > 100).select("order_id", "customer", "amount").sort("order_id")
    var result = big.collect()
    print(result)
    print(result.num_rows(), result.num_columns(), ", ".join(result.column_names()))

    # table() lends the rows as an Arrow Table: a cell is read by its column
    # index and row, a column's index found by its name.
    ref table = result.table()
    var amount = table.column_index("amount")
    var total = 0
    for row in range(table.num_rows()):
        print(table.value_i64(0, row), table.value_str(1, row), table.value_i64(amount, row))
        total += Int(table.value_i64(amount, row))
    print("total", total)

    # Collecting the frame again runs it again, and gives a new Result with
    # the same rows.
    var again = big.collect()
    print(again.num_rows() == result.num_rows(), again.table().value_str(1, 2))
