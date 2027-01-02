import komira
from komira import col, scan_csv, scan_parquet


def main() raises:
    # Events as (user, time), out of order.
    with open("events.csv", "w") as f:
        f.write(
            "user_id,ts\n1,2026-09-01 10:30:00\n1,2026-09-01 09:00:00\n1,2026-09-01 09:25:00\n"
            + "1,2026-09-01 09:10:00\n1,2026-09-01 10:31:00\n2,2026-09-01 12:00:00\n"
            + "2,2026-09-01 12:30:00\n2,2026-09-01 13:00:01\n3,2026-09-02 08:00:00\n"
        )

    # Each time as seconds since 1970-01-01, to compare with a gap in seconds.
    var events = scan_csv("events.csv").with_columns(col("ts").str.to_datetime().dt.epoch("s").alias("t"))

    # A new session starts at an event with no event of the same user in the
    # 30 minutes (1800 seconds) before it. join_where pairs each event with
    # the user's events in that gap; an anti join keeps the events that have
    # none: the session starts, written to a file.
    var earlier = events.select(col("user_id").alias("p_user"), col("t").alias("p_t"))
    var continued = events.join_where(
        earlier, col("user_id") == col("p_user"), col("p_t") < col("t"), col("p_t") >= col("t") - 1800
    )
    var starts = events.join(continued.select("user_id", "t"), ["user_id", "t"], how="anti")
    starts.select(col("user_id").alias("s_user"), col("t").alias("s_t")).sink_parquet("starts.parquet")

    # An event's session number is the count of its user's session starts at
    # or before it.
    var numbered = (
        events.join_where(scan_parquet("starts.parquet"), col("user_id") == col("s_user"), col("s_t") <= col("t"))
        .group_by("user_id", "ts")
        .agg(komira.len().alias("session_no"))
    )
    print(numbered.sort("user_id", "ts").collect())

    # One row per session, with the number of events it holds.
    var sessions = numbered.group_by("user_id", "session_no").agg(komira.len().alias("events"))
    print(sessions.sort("user_id", "session_no").collect())
