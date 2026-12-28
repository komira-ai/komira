# =============================================================================
# ssh_client/tests/test_openssh_integration.mojo — the client against
# OpenSSH's sshd (the pinned conda-forge build, //third_party/openssh), run on
# the build farm by //src/ssh_client:ssh_client_openssh_integration.
#
# sshd runs as a child process (`sshd -i`: one connection over its standard
# input and output), as the worker's own user, with the fixture host key, the
# fixture CA as its only trusted user CA and `operator` as the principal that
# logs in as that user. The test carries the bytes both ways and checks that:
# the client opens a shell with a pty on sshd; the shell answers a command
# (`echo` of an arithmetic expansion, which only a shell turns into its
# value); its standard input is a terminal (`tty` prints a /dev/pts path);
# and `exit` ends the shell, which sshd reports with end of file and a close.
#
# A wait for sshd's output is bounded only as a hang guard: a test that
# reaches the bound fails with sshd's log, and no answer depends on time.
# =============================================================================

from std.ffi import external_call
from std.os.path import realpath
from std.sys import argv
from std.testing import assert_equal, assert_true

from runtime_paths import read_data, test_tmpdir
from ssh_keys import CERTIFICATE_TYPE, parse_certificate
from supervisor import ChildSpec, Supervisor

from ssh_client import ClientRandom, ShellLogin, SshClient

comptime _FIXTURES = "src/ssh_client/tests/fixtures/"
comptime _PIN = "SHA256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY"
comptime _GUARD_MS = 60000
comptime _MAX_ROUNDS = 400


def _absolute(path: String) raises -> String:
    return realpath(path)


def _flag(name: String) raises -> String:
    """The value of `--<name>=<value>` among the test's arguments (BUCK
    passes them), each of its `:`-separated paths made absolute: sshd runs
    its helpers by absolute path."""
    var want = "--" + name + "="
    var args = argv()
    for i in range(1, len(args)):
        var a = String(args[i])
        if a.startswith(want):
            var paths = List[String]()
            for part in String(a[byte = want.byte_length() :]).split(":"):
                paths.append(_absolute(String(part)))
            return String(":").join(paths)
    raise Error("missing flag " + want + "<value> (the mojo_test's args in BUCK give it)")


# FFI-BOUNDARY: sets the host key file's mode with libc `chmod`. The pointer
# passed is the NUL-terminated path of a local `String`, alive across the
# synchronous call; libc keeps none, and nothing is allocated that the test
# must free.
def _chmod(path: String, mode: Int) raises:
    var p = path
    # SAFETY: `p` pins the NUL-terminated path for the synchronous call;
    # chmod keeps no pointer.
    var rc = external_call["chmod", Int32](
        p.as_c_string_slice().unsafe_ptr(), UInt32(mode)
    )
    if rc != 0:
        raise Error("test: chmod failed for '" + path + "'")


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _login_user() raises -> String:
    """The worker's own user name, which sshd logs in as."""
    var spec = ChildSpec(String("/usr/bin/id"))
    spec.with_arg("-un")
    var child = Supervisor()
    if child.spawn(spec) < 0:
        raise Error("test: /usr/bin/id did not start")
    var name = child.drain_pipe(child.stdout_fd())
    _ = child.wait_exit()
    return String(name.strip())


def _sshd_config(dir: String) raises -> String:
    var key = dir + "/host_ed25519"
    _write(key, read_data(_FIXTURES + "host_ed25519"))
    _chmod(key, 0o600)
    _write(dir + "/ca.pub", read_data(_FIXTURES + "ca_ed25519.pub"))
    _write(dir + "/principals", "operator\n")
    var config = dir + "/sshd_config"
    var lines = List[String]()
    lines.append("HostKey " + key)
    lines.append("TrustedUserCAKeys " + dir + "/ca.pub")
    lines.append("AuthorizedPrincipalsFile " + dir + "/principals")
    lines.append("AuthorizedKeysFile none")
    lines.append("PasswordAuthentication no")
    lines.append("KbdInteractiveAuthentication no")
    lines.append("StrictModes no")
    lines.append("PidFile none")
    lines.append("PrintMotd no")
    lines.append("PrintLastLog no")
    lines.append("LogLevel DEBUG1")
    lines.append("SshdSessionPath " + _flag("sshd-session"))
    lines.append("SshdAuthPath " + _flag("sshd-auth"))
    var text = String("")
    for ref line in lines:
        text += line + "\n"
    _write(config, text)
    return config^


struct Connection(Movable):
    """sshd as a child process, and the client whose bytes it carries."""

    var child: Supervisor
    var client: SshClient
    var log: String

    def __init__(out self) raises:
        var dir = test_tmpdir()
        var spec = ChildSpec(_flag("sshd"))
        spec.with_arg("-i")
        spec.with_arg("-e")
        spec.with_arg("-f")
        spec.with_arg(_sshd_config(dir))
        var env = List[String]()
        env.append("LD_LIBRARY_PATH=" + _flag("libs"))
        env.append("LD_PRELOAD=" + _flag("tty-group-shim"))
        env.append("PATH=/usr/bin:/bin")
        spec.set_env(env^)
        spec.set_stdin_pipe()
        self.child = Supervisor()
        if self.child.spawn(spec) < 0:
            raise Error("test: sshd did not start")
        _ = self.child.set_nonblocking(self.child.stdout_fd())
        _ = self.child.set_nonblocking(self.child.stderr_fd())
        var certificate = parse_certificate(
            String(
                CERTIFICATE_TYPE,
                " ",
                read_data(_FIXTURES + "user_cert.b64").strip(),
            )
        )
        var pins = List[String]()
        pins.append(_PIN)
        self.client = SshClient(
            "komira_ssh_client_test",
            pins^,
            ShellLogin(_login_user(), Array[UInt8, 32](fill=UInt8(0x5A)), certificate),
            80,
            24,
            ClientRandom.draw(),
        )
        self.log = String("")

    def _drain_log(mut self):
        while True:
            var chunk = self.child.read_available(self.child.stderr_fd())
            if chunk.text.byte_length() == 0:
                return
            self.log += chunk.text

    def _fail(mut self, what: String) -> Error:
        self._drain_log()
        return Error(String("test: ", what, "; sshd's log:\n", self.log))

    def round(mut self) raises:
        """Writes what the client has to send, then waits for sshd's next
        bytes and gives them to the client."""
        var out = self.client.outgoing()
        if len(out) > 0:
            var written = self.child.write_stdin(String(unsafe_from_utf8=Span(out)))
            if written != len(out):
                raise self._fail("sshd stopped reading")
        if self.child.wait_readable(self.child.stdout_fd(), _GUARD_MS) != 1:
            raise self._fail("sshd sent nothing within the hang guard")
        var chunk = self.child.read_available(self.child.stdout_fd())
        if chunk.eof:
            raise self._fail("sshd closed the connection")
        try:
            self.client.receive(chunk.text.as_bytes())
        except e:
            raise self._fail(String("the client refused sshd: ", e))
        self._drain_log()

    def open(mut self) raises:
        for _ in range(_MAX_ROUNDS):
            if self.client.is_open():
                return
            self.round()
        raise self._fail("no shell after every round")

    def run(mut self, command: String, want: String) raises -> String:
        """Sends `command` and a line end, and gives the shell's output up to
        and including `want`."""
        var line = (command + "\n").as_bytes()
        assert_equal(self.client.send(line), len(line))
        var screen = String("")
        for _ in range(_MAX_ROUNDS):
            self.round()
            screen += String(unsafe_from_utf8=Span(self.client.output()))
            if want in screen:
                return screen^
        raise self._fail(String("no '", want, "' from the shell; it wrote: ", screen))


def test_a_pty_and_a_shell_on_openssh_answer() raises:
    var c = Connection()
    c.open()
    _ = c.run("echo komira-$((6*7))", "komira-42")
    _ = c.run("tty", "/dev/pts/")
    var line = String("exit\n").as_bytes()
    assert_equal(c.client.send(line), len(line))
    for _ in range(_MAX_ROUNDS):
        if not c.client.is_open():
            break
        c.round()
    assert_true(c.client.shell_ended())
    c.client.close()
    var out = c.client.outgoing()
    _ = c.child.write_stdin(String(unsafe_from_utf8=Span(out)))
    c.child.close_stdin()
    _ = c.child.drain_pipe(c.child.stdout_fd())
    _ = c.child.wait_exit()


def main() raises:
    # Called directly: the test's arguments are its flags, which the test
    # suite runner would refuse.
    test_a_pty_and_a_shell_on_openssh_answer()
    print("PASS test_a_pty_and_a_shell_on_openssh_answer")
