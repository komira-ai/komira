from komira import LazyFrame, col, from_epoch, scan_csv


def show(frame: LazyFrame, path: String) raises:
    # print(result) cannot show a Datetime column yet, so the table is
    # written to a CSV file and the file is printed.
    frame.sink_csv(path)
    with open(path, "r") as f:
        print(f.read(), end="")


def main() raises:
    # Unix timestamps in seconds and in milliseconds.
    with open("events.csv", "w") as f:
        f.write("unix_s,unix_ms\n1788220800,1788220800123\n1788224461,1788224461500\n1788438896,1788438896007\n")
    var events = scan_csv("events.csv")

    # from_epoch reads an integer as a count of its unit since 1970-01-01:
    # seconds by default, milliseconds with "ms". Both give a Datetime.
    var stamped = events.with_columns(from_epoch("unix_s").alias("ts"), from_epoch("unix_ms", "ms").alias("ts_ms"))
    show(stamped.select("unix_s", "ts", "unix_ms", "ts_ms").sort("unix_s"), "stamped.csv")

    # dt.epoch gives the Datetime back as a count of the unit asked for.
    var back = stamped.select(
        col("unix_s"),
        col("ts").dt.epoch("s").alias("back_s"),
        col("unix_ms"),
        col("ts_ms").dt.epoch("ms").alias("back_ms"),
    )
    print(back.sort("unix_s").collect())

    # Datetime text read with str.to_datetime() goes to seconds the same way.
    with open("logins.csv", "w") as f:
        f.write("user,login\nana,2026-09-01 01:01:01\nbo,2026-09-03 12:34:56\n")
    var logins = scan_csv("logins.csv").with_columns(col("login").str.to_datetime().dt.epoch("s").alias("unix_s"))
    print(logins.sort("user").collect())
