# The form komira does not have yet: a CSV object in S3 read by a frame, as
# scan_csv(files("s3://.../east.csv")) (komira-ai/komira#2337). The check's
# stand-in for S3 serves the object, so the day komira reads it this runs to
# the end. It must fail with the line of probe_csv_object.error.txt.
from std.os import makedirs
from std.sys import argv

from komira import aws_keys, files, scan_csv


def main() raises:
    makedirs("sales/2026", exist_ok=True)
    with open("sales/2026/east.csv", "w") as f:
        f.write("region,amount\neast,120\neast,45\n")
    var keys = aws_keys("sales-reader", key_id="AKIDEXAMPLE", secret="stand-in-secret")
    var source = files("s3://sales/2026/east.csv", credential=keys^, region="eu-west-1", endpoint=String(argv()[1]), url_style="path")
    print(scan_csv(source).collect())
