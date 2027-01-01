from komira import col, scan_csv


def main() raises:
    # Di has no amount: the empty field reads as NULL.
    with open("orders.csv", "w") as f:
        f.write("order_id,customer,amount\n1,Ana,120\n2,Bo,80\n3,Cy,200\n4,Ana,45\n5,Di,\n")
    var orders = scan_csv("orders.csv")

    # collect() runs the frame; table() lends its rows. Loop over the row
    # numbers and read each cell by its column's index. drop_nulls leaves out
    # the row with no amount, which the next loop reads.
    var result = orders.drop_nulls().sort("order_id").collect()
    ref table = result.table()
    var customer = table.column_index("customer")
    var amount = table.column_index("amount")
    for row in range(table.num_rows()):
        print(Int(table.value_i64(0, row)), table.value_str(customer, row), Int(table.value_i64(amount, row)))

    # A NULL cell: the value readers do not say a cell is NULL, so ask the
    # column first. The rows come in batches: loop over each batch, then its
    # rows.
    var all_rows = orders.sort("order_id").collect()
    ref rows = all_rows.table()
    for i in range(rows.num_chunks()):
        ref batch = rows.chunk(i)
        for row in range(batch.num_rows()):
            var name = batch.column_as_string(customer).get(row)
            if batch.column_at(amount).is_null_at(row):
                print(name, "has no amount")
            else:
                print(name, Int(batch.column_as_primitive_int64(amount).get(row)))

    # Let the frame do the work a loop would do: sum in the engine, and loop
    # over the few rows of the answer.
    var totals = orders.drop_nulls().group_by("customer").agg(col("amount").sum().alias("total"))
    var answer = totals.sort("customer").collect()
    ref by_customer = answer.table()
    for row in range(by_customer.num_rows()):
        print(by_customer.value_str(0, row), "spent", Int(by_customer.value_i64(1, row)))
