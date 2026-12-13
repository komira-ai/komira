# A peer the test never waited for (it raised, or returned early) is killed
# when its PeerGroup goes, and what it printed is reported: the pinned
# busybox's `sh` prints a line on stdout and one on stderr, then execs
# busybox `sleep`, so it is still running. Once both lines are read,
# `kill_unreaped` (what `__del__` prints) SIGKILLs and reaps it and returns
# both streams, by exact equality; a second call finds nothing left to kill.
# A peer that was waited for is not reported.

from std.testing import assert_equal

from komira_tls_interop_e2e import START_HANG_GUARD_MS, PeerGroup, flag


def _sleeper(mut peers: PeerGroup, busybox: String, label: String) raises -> Int:
    var args: List[String] = [
        String("sh"), String("-c"), String('echo "to stdout"; echo "to stderr" >&2; exec "$0" sleep 100000'), busybox,
    ]
    return peers.start(label, busybox, args)


def test_an_unreaped_peer_is_killed_and_reported(busybox: String) raises:
    var peers = PeerGroup()
    var h = _sleeper(peers, busybox, String("sleeper"))
    peers.wait_for_line(h, String("to stdout"), START_HANG_GUARD_MS)
    peers.wait_for_line(h, String("to stderr"), START_HANG_GUARD_MS)
    assert_equal(
        peers.kill_unreaped(),
        String("sleeper: still running when the test ended, killed\n--- stdout ---\nto stdout\n")
        + "--- stderr ---\nto stderr\n--------------\n",
    )
    assert_equal(peers.kill_unreaped(), String(""))


def test_a_reaped_peer_is_not_reported(busybox: String) raises:
    var peers = PeerGroup()
    var h = _sleeper(peers, busybox, String("sleeper"))
    peers.wait_for_line(h, String("to stderr"), START_HANG_GUARD_MS)
    _ = peers.kill(h, START_HANG_GUARD_MS)
    assert_equal(peers.kill_unreaped(), String(""))


def main() raises:
    var busybox = flag(String("busybox"))
    test_an_unreaped_peer_is_killed_and_reported(busybox)
    test_a_reaped_peer_is_not_reported(busybox)
    print("test_peer_group_teardown PASS")
