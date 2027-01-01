from komira import col, scan_csv, scan_ndjson


def main() raises:
    # Every value here is text, as in many exported files: a JSON string
    # reads as a str column.
    with open("items.ndjson", "w") as f:
        f.write('{"id":"1","price":"1.5","qty":"3"}\n{"id":"2","price":"2.25","qty":"4"}\n{"id":"3","price":"10","qty":"5"}\n')
    var items = scan_ndjson("items.ndjson")
    print(items.sort("id").collect())

    # cast(dtype) changes a column's type; with_columns puts each cast column
    # in place of the one it replaces.
    var typed = items.with_columns(col("id").cast("int64"), col("price").cast("float64"), col("qty").cast("int32"))
    print(typed.sort("id").collect())

    # A float becomes an integer by truncation: 2.25 gives 2.
    print(typed.select(col("id"), col("price").cast("int64").alias("whole")).sort("id").collect())

    # A value that does not convert fails the query; with strict=False it is
    # NULL instead.
    with open("counts.ndjson", "w") as f:
        f.write('{"id":1,"qty":"3"}\n{"id":2,"qty":"n/a"}\n')
    var counts = scan_ndjson("counts.ndjson")
    print(counts.with_columns(col("qty").cast("int64", strict=False)).sort("id").collect())

    # The other way: numbers to text and to a float.
    with open("nums.csv", "w") as f:
        f.write("id,qty\n1,3\n2,4\n3,5\n")
    var nums = scan_csv("nums.csv").with_columns(col("id").cast("string"), col("qty").cast("float64"))
    print(nums.sort("qty").collect())
