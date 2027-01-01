"""The `komira` package's frames over `az://` sources, read by libkomira from
komira_azure_blob_e2e's fake Blob service: an http_server on 127.0.0.1, port 0,
that recomputes every request's Shared Key signature and refuses a mismatch
with 403 AuthenticationFailed.

The fake is stepped on one thread of a fork-join pair (`serve_while`) while
the frames run on the other (`_Leg.run`); the leg keeps what each frame
answered or raised, and the test compares it after the join. The account is
the published Azurite development account, the container `lake`.

What it holds:
- one blob and a glob of two blobs, read with `azure_key`, give the rows in id
  order and the aggregate of the same frame over the local files;
- a Shared Key of another value is refused when the source is bound, as the
  store's refusal word for word, naming the blob and not the key, and the
  fake counted the refused signatures; the same service then reads the blob
  with the right key.
"""

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, azure_key, files, scan_parquet
from komira_azure_blob_e2e import AZURITE_ACCOUNT, AZURITE_KEY_B64, BlobServeLoop, ClientLeg, FakeBlobService, serve_while
from komira_error import KomiraError

from komira_objectstore_e2e.lake import CUT, ROWS, Lake, aggregate, object_bytes, rows

comptime _CONTAINER = "lake"
# Valid base64 of other bytes than the Azurite key.
comptime _WRONG_KEY = "b3RoZXIta29taXJhLWZha2UtYXp1cmUta2V5LWJ5dGVz"


def _remote(port: UInt16, key: String, account_key: String) raises KomiraError -> LazyFrame:
    var credential = azure_key("lake-reader", account=String(AZURITE_ACCOUNT), key=account_key)
    return scan_parquet(files("az://lake/" + key, credential=credential^, endpoint="http://127.0.0.1:" + String(port)))


@fieldwise_init
struct _Answer(Copyable, Movable):
    """What one frame over the store gave: its rows in id order and its
    aggregate, or the text of its refusal (`refused`)."""

    var rows: List[String]
    var aggregate: String
    var refused: String


struct _Leg(ClientLeg):
    """The frames of one test, run on the client thread: each of `keys` read
    with `account_key`, in order."""

    var port: UInt16
    var keys: List[String]
    var account_keys: List[String]
    var answers: List[_Answer]

    def __init__(out self, port: UInt16, var keys: List[String], var account_keys: List[String]):
        self.port = port
        self.keys = keys^
        self.account_keys = account_keys^
        self.answers = List[_Answer]()

    def run(mut self) raises:
        for i in range(len(self.keys)):
            try:
                self.answers.append(_answer(self.port, self.keys[i], self.account_keys[i]))
            except e:
                self.answers.append(_Answer(List[String](), String(""), String(e)))


def _answer(port: UInt16, key: String, account_key: String) raises -> _Answer:
    var frame = _remote(port, key, account_key)
    return _Answer(rows(frame.sort("id").collect()), aggregate(frame), String(""))


def _service(lake: Lake) raises -> FakeBlobService:
    var s = FakeBlobService(String(AZURITE_ACCOUNT), String(AZURITE_KEY_B64), String(_CONTAINER), 2)
    s.put(String("readings.parquet"), object_bytes(lake.readings))
    s.put(String("parts/part-0.parquet"), object_bytes(lake.parts[0]))
    s.put(String("parts/part-1.parquet"), object_bytes(lake.parts[1]))
    return s^


def _run(lake: Lake, var keys: List[String], var account_keys: List[String]) raises -> Tuple[List[_Answer], Int]:
    """The answers of the frames over `keys`, and the requests the service
    refused for their signature."""
    var loop = BlobServeLoop(_service(lake))
    var leg = _Leg(loop.port(), keys^, account_keys^)
    serve_while(loop, leg)
    return (leg.answers.copy(), loop.service.auth_failures)


def _assert_local(answer: _Answer, local: LazyFrame, expected_rows: Int) raises:
    assert_equal(answer.refused, "")
    var want = rows(local.sort("id").collect())
    assert_equal(len(want), expected_rows)
    assert_equal(len(answer.rows), len(want))
    for i in range(len(want)):
        assert_equal(answer.rows[i], want[i])
    assert_equal(answer.aggregate, aggregate(local))


def test_one_blob_and_a_glob_of_two_read_the_rows_of_the_local_files() raises:
    var lake = Lake.write("az_reads")
    var got = _run(
        lake,
        ["readings.parquet", "parts/*.parquet", "parts/part-1.parquet"],
        [String(AZURITE_KEY_B64), String(AZURITE_KEY_B64), String(AZURITE_KEY_B64)],
    )
    var answers = got[0].copy()
    assert_equal(len(answers), 3)
    _assert_local(answers[0], scan_parquet(lake.readings), ROWS)
    _assert_local(answers[1], scan_parquet(lake.parts_glob), ROWS)
    _assert_local(answers[2], scan_parquet(lake.parts[1]), ROWS - CUT)
    assert_equal(got[1], 0)


def test_a_wrong_shared_key_is_the_stores_refusal_naming_no_key() raises:
    var lake = Lake.write("az_wrong")
    var got = _run(lake, ["readings.parquet", "readings.parquet"], [String(_WRONG_KEY), String(AZURITE_KEY_B64)])
    var answers = got[0].copy()
    assert_equal(len(answers), 2)
    assert_equal(answers[0].refused, "StoreError[PERMISSION_DENIED] HEAD az://lake/readings.parquet status=403")
    assert_false(_WRONG_KEY in answers[0].refused)
    assert_false(String(AZURITE_KEY_B64) in answers[0].refused)
    assert_true(got[1] > 0)
    _assert_local(answers[1], scan_parquet(lake.readings), ROWS)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
