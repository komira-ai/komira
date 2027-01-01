from std.os import makedirs
from std.sys import argv

from komira import anonymous, azure_key, col, files, scan_csv, scan_parquet


def main() raises:
    # Two small Parquet files, written under reports/2026/ of the folder the
    # program runs in.
    makedirs("reports/2026", exist_ok=True)
    with open("q1.csv", "w") as f:
        f.write("product,units\ntea,30\ncake,12\n")
    with open("q2.csv", "w") as f:
        f.write("product,units\ntea,41\ncake,9\n")
    scan_csv("q1.csv").sink_parquet("reports/2026/q1.parquet")
    scan_csv("q2.csv").sink_parquet("reports/2026/q2.parquet")

    # The check starts a stand-in for Azure Blob beside the program, which
    # serves the folder reports/ as the container `reports` of the Azurite
    # emulator's account, and gives its address as the second argument.
    # Against Azure, leave out endpoint.
    var endpoint = String(argv()[2])

    # The account and its Shared Key (azure_sas takes a shared access
    # signature instead). Its name is yours to choose; its values come from
    # where you keep secrets (these are the Azurite emulator's public ones).
    var key = azure_key(
        "reports-reader",
        account="devstoreaccount1",
        key="Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==",
    )
    print(key)

    var reports = scan_parquet(files("az://reports/2026/*.parquet", credential=key.copy(), endpoint=endpoint))
    print(reports.group_by("product").agg(col("units").sum().alias("units")).sort("product").collect())
    var q1 = scan_parquet(files("az://reports/2026/q1.parquet", credential=key.copy(), endpoint=endpoint))
    print(q1.sort("units").collect())

    # Google Cloud Storage is read with gcp_token, an OAuth access token; an
    # unsigned read of a gs:// location is refused by name.
    try:
        _ = scan_parquet(files("gs://events/2026/*.parquet", credential=anonymous())).collect()
    except e:
        print(e.code.value())
