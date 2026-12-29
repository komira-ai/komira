# AzureFs takes its runtime from its caller: the same container, read through
# komira_test_fake_azure's fake Blob service (signed with a Shared Key, blobs
# in memory, no socket), gives the same size, bytes and footer whether the
# caller passes PerCoreAsyncRuntime or BlockingRuntime as `RT`, and a clone
# builds its own client from the spec's factories on either.
from std.sys.info import CompilationTarget
from std.testing import assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from async_rt.runtime.runtime_trait import Runtime
from azure_blob import AzureClientSpec, AzureConfig, AzureCredential, AzureFs
from azure_core import AzureSharedKey

from komira_test_fake_azure import FakeAzureConnector

comptime _ACCOUNT = "devstoreaccount1"
comptime _FAKE_KEY = "VGhpcyBpcyBhIGZha2Uga2V5IGZvciB0ZXN0aW5nIDEyMzQ1Njc4OTAxMjMK"
comptime _Blocking = BlockingRuntime[NoopSink]
comptime _PerCore = PerCoreAsyncRuntime[NoopSink]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _mk_box() raises -> FakeAzureConnector:
    var c = FakeAzureConnector()
    c.seed("box", "d/digits", _bytes("0123456789"))
    return c^


def _fs_per_core() raises -> AzureFs[_PerCore, FakeAzureConnector]:
    """An AzureFs on `box` with PerCoreAsyncRuntime as the caller's runtime."""
    return AzureFs[_PerCore, FakeAzureConnector](
        String("box"),
        AzureClientSpec[_PerCore, FakeAzureConnector](
            AzureConfig.azurite(String(_ACCOUNT)),
            AzureCredential.shared_key(AzureSharedKey(String(_ACCOUNT), String(_FAKE_KEY))),
            _mk_box,
            _reactor,
        ),
    )


def _fs_blocking() raises -> AzureFs[_Blocking, FakeAzureConnector]:
    """An AzureFs on `box` with BlockingRuntime as the caller's runtime."""
    return AzureFs[_Blocking, FakeAzureConnector](
        String("box"),
        AzureClientSpec[_Blocking, FakeAzureConnector](
            AzureConfig.azurite(String(_ACCOUNT)),
            AzureCredential.shared_key(AzureSharedKey(String(_ACCOUNT), String(_FAKE_KEY))),
            _mk_box,
            _reactor,
        ),
    )


def _read_digits[RT: Runtime](fs: AzureFs[RT, FakeAzureConnector]) raises:
    """The size, three bytes from offset 2 and the footer of `d/digits`."""
    assert_equal(fs.file_size("d/digits"), 10)
    var h = fs.open("d/digits")
    var buf = fs.read_at(h, 2, 3)
    var got = buf.view_range_ro(0, 3).into_span()
    assert_equal(Int(got[0]), ord("2"))
    assert_equal(Int(got[1]), ord("3"))
    assert_equal(Int(got[2]), ord("4"))
    var footer = fs.read_footer("d/digits", 4)
    assert_equal(footer.file_size, 10)


def test_a_read_on_the_per_core_runtime() raises:
    var fs = _fs_per_core()
    _read_digits(fs)


def test_a_read_on_the_blocking_runtime() raises:
    var fs = _fs_blocking()
    _read_digits(fs)


def test_a_clone_reads_on_the_runtime_of_its_source() raises:
    var fs = _fs_blocking()
    _read_digits(fs)
    var twin = fs.clone()
    _read_digits(twin)


def main() raises:
    test_a_read_on_the_per_core_runtime()
    test_a_read_on_the_blocking_runtime()
    test_a_clone_reads_on_the_runtime_of_its_source()
    print("OK")
