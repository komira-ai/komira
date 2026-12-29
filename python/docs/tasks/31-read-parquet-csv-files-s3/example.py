import http.server
import io
import threading

import pyarrow as pa
import pyarrow.parquet as pq

import komira
import komira.pl as kpl


# A stand-in for S3 on this machine, so the program runs with no account and
# no network: it serves the objects below by path, as an S3 emulator does.
# Against real S3, leave it out and drop endpoint= below.
def parquet_bytes(table):
    out = io.BytesIO()
    pq.write_table(table, out)
    return out.getvalue()


OBJECTS = {
    "/sales/2026/east.parquet": parquet_bytes(pa.table({"region": ["east", "east"], "amount": [120, 45]})),
    "/sales/2026/west.parquet": parquet_bytes(pa.table({"region": ["west", "west"], "amount": [80, 150]})),
}


class StandIn(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path, _, query = self.path.partition("?")
        status, headers = 200, {}
        if "list-type=2" in query:  # ListObjectsV2: every key; the client filters
            keys = "".join(f"<Contents><Key>{k[len('/sales/'):]}</Key><Size>{len(v)}</Size></Contents>"
                           for k, v in sorted(OBJECTS.items()))
            body = f"<ListBucketResult><IsTruncated>false</IsTruncated>{keys}</ListBucketResult>".encode()
        elif path in OBJECTS:
            body = whole = OBJECTS[path]
            headers["ETag"] = f'"{len(whole):x}"'
            if self.command == "GET" and "Range" in self.headers:  # bytes=a-b, bytes=a-, bytes=-n
                a, b = self.headers["Range"][len("bytes="):].split("-")
                first = max(len(whole) - int(b), 0) if a == "" else int(a)
                last = len(whole) - 1 if a == "" or b == "" else min(int(b), len(whole) - 1)
                body, status = whole[first:last + 1], 206
                headers["Content-Range"] = f"bytes {first}-{last}/{len(whole)}"
        else:
            status, body = 404, b"<Error><Code>NoSuchKey</Code></Error>"
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(body)
        self.close_connection = True

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), StandIn)
threading.Thread(target=server.serve_forever, daemon=True).start()
endpoint = f"http://127.0.0.1:{server.server_address[1]}"

# The credential: its name is yours to choose; its values come from where you
# keep secrets (these are the stand-in's, which checks none).
keys = komira.AwsKeys("sales-reader", key_id="AKIDEXAMPLE", secret="stand-in-secret")
print(keys)

with komira.Session() as s:
    # One object, or a glob of objects, read into a frame. The credential is
    # sealed on the session under its name, and the frame's plan holds only the
    # name the source is bound under, never a key or an address.
    east = komira.read_parquet(komira.files(
        "s3://sales/2026/east.parquet", credential=keys, region="eu-west-1", endpoint=endpoint,
    ), session=s)
    print(east.columns)
    print(east.sort_values("amount").materialize().to_arrow().to_pylist())
    print(east.agg(orders=("amount", "count"), total=("amount", "sum")).materialize().to_arrow().to_pylist())
    everything = kpl.scan_parquet(komira.files(
        "s3://sales/2026/*.parquet", credential=keys, region="eu-west-1", endpoint=endpoint,
    ), session=s)
    by_region = everything.group_by("region").agg(kpl.col("amount").sum().alias("total")).sort("region")
    for row in by_region.collect().to_arrow().to_pylist():
        print(row)
    print(everything.filter(kpl.col("amount") > 100).sort("amount").collect().to_arrow().to_pylist())

    # CSV objects in S3 are not read yet: the engine has no object-store reader
    # of CSV objects, and a frame reader refuses the source by name before it
    # asks the store for anything (probe_csv_object.py).
    try:
        komira.read_csv(komira.files("s3://sales/2026/east.csv", credential=keys, region="eu-west-1",
                                     endpoint=endpoint), session=s)
    except komira.KomiraError as e:
        print(type(e).__name__, e.code)

    # What komira does not read yet is refused by name when you read it.
    try:
        komira.read_parquet(komira.files("https://example.com/sales/2026.parquet", credential=komira.ANONYMOUS), session=s)
    except komira.KomiraError as e:
        print(type(e).__name__, e.code)

server.shutdown()
