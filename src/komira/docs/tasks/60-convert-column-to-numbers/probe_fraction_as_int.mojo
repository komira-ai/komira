# The form komira does not have yet: an int64 cast of text that reads it as
# polars does, so '2.5' and '1e3' are no int64 and become NULL with
# strict=False (komira-ai/komira#3111). Today the cast gives 3 and 1000. It
# must fail with the line of probe_fraction_as_int.error.txt.
import komira
from komira import col, scan_csv


def main() raises:
    with open("raw.csv", "w") as f:
        f.write("sensor,reading\nc,2.5\ne,1e3\n")
    var cast = scan_csv("raw.csv").select(col("reading").cast("int64", strict=False).alias("n"))
    var counted = cast.drop_nulls().select(komira.len().alias("n")).collect()
    var numbers = Int(counted.table().value_i64(0, 0))
    if numbers != 0:
        raise Error(String(numbers) + " of the texts '2.5' and '1e3' cast to an int64, where polars makes both NULL")
