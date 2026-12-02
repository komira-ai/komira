# The form komira does not have yet: komira.read_parquet of an s3:// URL, as
# pandas and polars read one (the design of komira-ai/komira#2337). A stand-in
# for S3 on this machine serves the object, so the day komira reads it this runs
# to the end. It must fail with the line of probe_read_parquet_url.error.txt.
import http.server
import io
import os
import threading

import pyarrow as pa
import pyarrow.parquet as pq

import komira


def parquet_bytes(table):
    out = io.BytesIO()
    pq.write_table(table, out)
    return out.getvalue()


OBJECTS = {
    "/sales/2026/east.parquet": parquet_bytes(pa.table({"region": ["east", "east"], "amount": [120, 45]})),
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

# A bare URL carries no credential, so it is read with the process's own AWS
# identity, the provider-standard way: the AWS_* variables of the chain. They
# are put back afterwards, since other programs may run in this process.
saved = dict(os.environ)
os.environ.update({
    "AWS_ACCESS_KEY_ID": "AKIDEXAMPLE",
    "AWS_SECRET_ACCESS_KEY": "stand-in-secret",
    "AWS_REGION": "eu-west-1",
    "AWS_ENDPOINT_URL_S3": endpoint,
    "AWS_EC2_METADATA_DISABLED": "true",
})
try:
    print(komira.read_parquet("s3://sales/2026/east.parquet").columns)
finally:
    os.environ.clear()
    os.environ.update(saved)
    server.shutdown()
