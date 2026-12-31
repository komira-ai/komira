from komira import col, scan_csv


def main() raises:
    with open("readings.csv", "w") as f:
        f.write("id,reading\n1,5\n2,10\n3,19\n4,25\n5,40\n")
    with open("bands.csv", "w") as f:
        f.write("band,lo,hi\nlow,0,9\nmid,10,19\nhigh,20,29\n")

    # join_where keeps each pair of a reading and a band for which every
    # condition holds: here the reading is between the band's bounds, both
    # bounds counted.
    var readings = scan_csv("readings.csv")
    var bands = scan_csv("bands.csv")
    var inside = readings.join_where(bands, col("reading").is_between(col("lo"), col("hi")))
    print(inside.select("id", "reading", "band").sort("id").collect())

    # Two conditions, which leave out the upper bound.
    var half_open = readings.join_where(bands, col("reading") >= col("lo"), col("reading") < col("hi"))
    print(half_open.select("id", "band").sort("id").collect())
