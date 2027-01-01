"""The object stores the Mojo task examples read from: an S3 and an Azure Blob
service on 127.0.0.1, each on a port of its own (port 0, so the kernel picks
it), that serve the files of a directory.

`TaskStore.start(root)` serves:
- S3 (s3_server's handler, SigV4 checked at the wall clock's time the store
  started): region `S3_REGION`, bucket `S3_BUCKET`, the one key
  `S3_KEY_ID` / `S3_SECRET`. Its objects are the files under `<root>/sales/`;
  an object's key is the path below that directory, with `/` separators.
- Azure Blob (komira_azure_blob_e2e's fake service, Shared Key checked):
  account `AZURITE_ACCOUNT` with key `AZURITE_KEY_B64`, container
  `AZURE_CONTAINER`. Its blobs are the files under `<root>/reports/`.

Each request first reads the files again, then is answered: the S3 store puts
each file that is new or changed (an object whose file is gone stays), and the
Azure service's blobs are replaced by the files, so a file written before a request is served by it, with no polling
and no race, whenever the store started. A directory that does not exist is an
empty bucket or container. An object whose bytes did not change keeps its
entity tag from one request to the next. The store re-reads every file on
every request, so it is for small files.

Each service is served from a thread of its own. `stop` ends both and gives
the number of requests each answered; `wait` blocks for as long as they run.
`task_store_main` is the program: `--root <absolute directory>` and nothing
else, the endpoint line on stdout once both listen, then serving until the
process is killed. It reads no environment variable.
"""

from std.memory import ArcPointer
from std.sys import stderr

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.named_thread import NamedThread, ThreadBody
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from atomic_alias import AtomicI64
from aws_core import FixedClock, SystemAwsClock
from fs.local_fs import LocalFs
from http_core.codec.types import HttpRequest, HttpResponse
from http_core.transport.grpc_emit import NoopGrpcDispatch
from http_server.dispatch import RequestDispatcher
from http_server.dispatch_streamed import StreamedRequestDispatcher, serve_one_iteration_streamed
from http_server.request_body import RequestBodyReader
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from objectstore import Path, SharedInMemoryConditionalStore
from s3_server import S3AccessKey, S3Handler, S3ServerConfig

from komira_azure_blob_e2e import AZURITE_ACCOUNT, AZURITE_KEY_B64, FakeBlobService, SERVE_POLL_TIMEOUT_US

comptime S3_REGION = "eu-west-1"
"""The S3 store's region."""
comptime S3_BUCKET = "sales"
"""The S3 store's bucket, and the directory of `root` it serves."""
comptime S3_KEY_ID = "AKIDEXAMPLE"
"""The access key id the S3 store knows: a public constant of this module."""
comptime S3_SECRET = "stand-in-secret"
"""The secret of `S3_KEY_ID`: a public constant of this module."""
comptime AZURE_CONTAINER = "reports"
"""The Azure store's container, and the directory of `root` it serves."""

comptime _RT = BlockingRuntime[NoopSink]
comptime _S3Inner = S3Handler[SharedInMemoryConditionalStore, FixedClock]
comptime _POLL_US: Int32 = 5_000
comptime _BODY_IDLE_MS = 10_000
comptime _LOOPBACK = "http://127.0.0.1:"


@fieldwise_init
struct _Entry(Copyable, Movable):
    """One file: its key (the path below its directory) and its bytes."""

    var key: String
    var data: List[UInt8]


def _read_bytes(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _files_under(directory: String) raises -> List[_Entry]:
    """Every regular file under `directory`, by key in byte order; none when
    the directory does not exist."""
    var out = List[_Entry]()
    var fs = LocalFs[NoopSink].new()
    var head = directory + "/"
    for path in fs.list(directory):
        if not path.startswith(head):
            continue
        var key = String(path[byte = head.byte_length() :])
        var at = len(out)
        while at > 0 and out[at - 1].key > key:
            at -= 1
        out.insert(at, _Entry(key^, _read_bytes(path)))
    return out^


struct _StopFlag(Movable):
    var stop: AtomicI64

    def __init__(out self):
        self.stop = AtomicI64(Int64(0))


struct _SyncedS3(StreamedRequestDispatcher):
    """s3_server's handler over a store brought to the files of `directory`
    before each request."""

    var inner: _S3Inner
    var store: SharedInMemoryConditionalStore
    var directory: String
    var known: List[_Entry]

    def __init__(out self, var inner: _S3Inner, var store: SharedInMemoryConditionalStore, var directory: String):
        self.inner = inner^
        self.store = store^
        self.directory = directory^
        self.known = List[_Entry]()

    def _sync(mut self) raises:
        """Put each file the store does not hold with these bytes."""
        for entry in _files_under(self.directory):
            var at = -1
            for i in range(len(self.known)):
                if self.known[i].key == entry.key:
                    at = i
                    break
            if at >= 0 and self.known[at].data == entry.data:
                continue
            _ = self.store.put(Path.parse(entry.key), entry.data)
            if at >= 0:
                self.known[at] = entry.copy()
            else:
                self.known.append(entry.copy())

    def dispatch_streamed[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest, mut body: RequestBodyReader) raises -> HttpResponse:
        self._sync()
        return self.inner.dispatch_streamed[RT](reactor, req^, body)


struct _SyncedBlob(RequestDispatcher):
    """The fake Blob service with its blobs brought to the files of
    `directory` before each request."""

    var service: FakeBlobService
    var directory: String

    def __init__(out self, var service: FakeBlobService, var directory: String):
        self.service = service^
        self.directory = directory^

    def _sync(mut self) raises:
        """Replace the blobs with the files when they differ from them."""
        var files = _files_under(self.directory)
        var same = len(files) == len(self.service.blobs)
        if same:
            for i in range(len(files)):
                if files[i].key != self.service.blobs[i].name or files[i].data != self.service.blobs[i].data:
                    same = False
                    break
        if same:
            return
        self.service.blobs.clear()
        for entry in files:
            self.service.put(entry.key, entry.data.copy())

    def dispatch[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest) raises -> HttpResponse:
        self._sync()
        return self.service.dispatch[RT](reactor, req^)


struct _S3Loop(ThreadBody):
    var server: HttpServer[NoopGrpcDispatch]
    var handler: _SyncedS3
    var flag: ArcPointer[_StopFlag]

    def __init__(out self, var server: HttpServer[NoopGrpcDispatch], var handler: _SyncedS3, flag: ArcPointer[_StopFlag]):
        self.server = server^
        self.handler = handler^
        self.flag = flag.copy()

    def run(mut self) raises:
        while self.flag[].stop.load() == Int64(0):
            _ = serve_one_iteration_streamed[_SyncedS3, _RT](self.server, self.handler, _POLL_US, _BODY_IDLE_MS)


struct _AzureLoop(ThreadBody):
    var server: HttpServer[NoopGrpcDispatch]
    var handler: _SyncedBlob
    var flag: ArcPointer[_StopFlag]

    def __init__(out self, var server: HttpServer[NoopGrpcDispatch], var handler: _SyncedBlob, flag: ArcPointer[_StopFlag]):
        self.server = server^
        self.handler = handler^
        self.flag = flag.copy()

    def run(mut self) raises:
        while self.flag[].stop.load() == Int64(0):
            _ = self.server.serve_one_iteration_dispatch[_SyncedBlob, _RT](self.handler, SERVE_POLL_TIMEOUT_US)


struct _StopOnDrop(Movable):
    """The serving threads' stop flag, raised when the store is dropped, so a
    store dropped without `stop` does not leave them serving."""

    var flag: ArcPointer[_StopFlag]

    def __init__(out self):
        self.flag = ArcPointer[_StopFlag](_StopFlag())

    def raise_stop(self):
        _ = self.flag[].stop.fetch_add(Int64(1))

    def __deinit__(deinit self):
        self.raise_stop()


struct TaskStore(Movable):
    """The two stores of the module header, serving."""

    var _stop: _StopOnDrop
    var _s3: Optional[NamedThread[_S3Loop]]
    var _azure: Optional[NamedThread[_AzureLoop]]
    var _s3_port: UInt16
    var _azure_port: UInt16

    def __init__(
        out self,
        var stop: _StopOnDrop,
        var s3: NamedThread[_S3Loop],
        var azure: NamedThread[_AzureLoop],
        s3_port: UInt16,
        azure_port: UInt16,
    ):
        self._stop = stop^
        self._s3 = Optional[NamedThread[_S3Loop]](s3^)
        self._azure = Optional[NamedThread[_AzureLoop]](azure^)
        self._s3_port = s3_port
        self._azure_port = azure_port

    @staticmethod
    def start(root: String) raises -> TaskStore:
        """Serve the files under `root` (module header); both listen when
        this returns."""
        var base = String(root.rstrip("/"))
        var stop = _StopOnDrop()

        var keys = List[S3AccessKey]()
        keys.append(S3AccessKey(String(S3_KEY_ID), String(S3_SECRET)))
        var clock = SystemAwsClock()
        var store = SharedInMemoryConditionalStore()
        var inner = _S3Inner(
            S3ServerConfig(String(S3_REGION), String(S3_BUCKET), keys^),
            store.clone(),
            FixedClock(clock.now_unix_seconds()),
        )
        var s3_server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=Router())
        var s3_port = s3_server.local_port()
        var s3_thread = NamedThread[_S3Loop](
            String("task-store-s3"),
            _S3Loop(s3_server^, _SyncedS3(inner^, store^, base + "/" + S3_BUCKET), stop.flag),
        )

        var service = FakeBlobService(String(AZURITE_ACCOUNT), String(AZURITE_KEY_B64), String(AZURE_CONTAINER), 1000)
        var azure_server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=Router())
        var azure_port = azure_server.local_port()
        var azure_thread = NamedThread[_AzureLoop](
            String("task-store-az"),
            _AzureLoop(azure_server^, _SyncedBlob(service^, base + "/" + AZURE_CONTAINER), stop.flag),
        )
        return TaskStore(stop^, s3_thread^, azure_thread^, s3_port, azure_port)

    def s3_endpoint(self) -> String:
        """`http://127.0.0.1:<port>`, the endpoint an S3 client is given."""
        return String(_LOOPBACK) + String(Int(self._s3_port))

    def azure_endpoint(self) -> String:
        """`http://127.0.0.1:<port>`, the endpoint an Azure client is given."""
        return String(_LOOPBACK) + String(Int(self._azure_port))

    def endpoint_line(self) -> String:
        """The line the program prints once both listen, without its line
        feed: the S3 endpoint, a space, the Azure endpoint."""
        return self.s3_endpoint() + " " + self.azure_endpoint()

    def stop(var self) raises -> Tuple[Int, Int]:
        """Stop serving; the requests the S3 and the Azure service answered."""
        self._stop.raise_stop()
        var s3 = self._s3.take()
        var azure = self._azure.take()
        var s3_loop = s3.join()
        var azure_loop = azure.join()
        return (s3_loop.handler.inner.requests, len(azure_loop.handler.service.log))

    def wait(var self) raises:
        """Block while the stores serve: until a serving thread raises (which
        this raises) or `stop` is raised from elsewhere."""
        var s3 = self._s3.take()
        var azure = self._azure.take()
        _ = s3.join()
        _ = azure.join()
        # `self` lives to here: its `_StopOnDrop` raises the stop flag when
        # it is dropped, and a value is dropped after its last use, so
        # without this use the threads would be stopped before the joins.
        _ = self._stop.flag


def root_of_args(args: List[String]) -> Optional[String]:
    """The directory of `--root <absolute directory>` when `args` (the
    program's arguments without its name) are exactly those two words."""
    if len(args) == 2 and args[0] == "--root" and args[1].startswith("/"):
        return Optional[String](args[1])
    return None


def task_store_main(args: List[String]) raises -> Int:
    """The program: serve until killed, or give the exit status 2 (one line on
    stderr) for arguments other than `--root <absolute directory>`."""
    var root = root_of_args(args)
    if not root:
        print("usage: task_store --root <absolute directory>", file=stderr)
        return 2
    var store = TaskStore.start(root.value())
    print(store.endpoint_line(), flush=True)
    store^.wait()
    return 0
