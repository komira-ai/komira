import pyarrow as pa
import pyarrow.parquet as pq

import komira

print(komira.__version__)     # the installed version
print(komira.abi_version())   # the engine's C ABI version: 1018 is 1.18

# A small Parquet file to read: six days of weather in three cities.
data = pa.table({
    "city": ["Oslo", "Lima", "Oslo", "Pune", "Lima", "Oslo"],
    "temp": [3, 18, 1, 31, 20, 5],
    "rain": [1.5, 0.0, 2.5, 4.0, 0.5, 1.0],
})
pq.write_table(data, "weather.parquet")

with komira.Session() as s:
    weather = komira.read_parquet("weather.parquet", session=s)

    # A frame is lazy: nothing runs until materialize(). An answer is a pyarrow
    # Table; to_pylist() gives its rows.
    total = weather.agg(days=("city", "size"), rain=("rain", "sum"))
    print(total.materialize().to_arrow().to_pylist())

    # A group-by with an aggregate and an order.
    by_city = weather.groupby("city").agg(days=("temp", "size"), mean=("temp", "mean"), hottest=("temp", "max"))
    table = by_city.sort_values("city").materialize().to_arrow()
    print(table.schema)
    for row in table.to_pylist():
        print(row)

    # Batch by batch with to_reader(), or by any Arrow library.
    hot = weather[weather["temp"] > 10][["city", "temp"]].sort_values("temp", ascending=False)
    print(hot.materialize().to_reader().read_all().to_pylist())
    print(pa.table(hot.materialize()).column("city").to_pylist())

    # A mistake raises komira.KomiraError, naming the file.
    try:
        komira.read_parquet("no_such_file.parquet", session=s)
    except komira.KomiraError as e:
        print(e)
print(s.closed)               # True: the session is freed
