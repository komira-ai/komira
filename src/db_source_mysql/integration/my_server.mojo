# =============================================================================
# db_source_mysql/integration/my_server.mojo — the pinned MySQL server
# (//third_party/mysql) run in the test's scratch directory, and the pinned
# DuckDB (//third_party/duckdb) with its mysql extension run against it, for
# //src/db_source_mysql:db_source_mysql_integration.
#
# `MyServer.start()`:
#
#   1. makes the server's tree in the scratch directory: a copy of
#      bin/mysqld and beside it lib/, a link to each pinned library (the
#      program finds lib/ relative to itself, after resolving its own links);
#   2. writes the init file: the login `komira`@`127.0.0.1` under a password
#      drawn from the system's random source for this run, with
#      caching_sha2_password and TLS required, granted every privilege on the
#      database `komira`, then setup.sql;
#   3. runs `mysqld --initialize-insecure` with that init file, so the data
#      directory and the tables exist before any connection is accepted; a
#      statement that fails makes it exit nonzero;
#   4. starts the server on 127.0.0.1 only, with TLS required for every
#      login, http_core's throwaway leaf certificate (issued by http_core's
#      test root, naming `localhost` and 127.0.0.1) as its certificate, on a
#      port the kernel chose for a listener the test closed just before, its
#      Unix socket in the data directory (a relative path: the scratch
#      directory is longer than a socket's path may be), no X protocol
#      listener, no binary log, and the time zone UTC;
#   5. reads the server's log until it says it accepts connections.
#
# The server is given `--no-defaults` and every directory it reads: the
# conda-forge build names directories of its build machine as defaults.
#
# A wait on a child's output is bounded only as a hang guard: a run that
# reaches the bound fails with the child's log, and no answer depends on time.
# =============================================================================

from std.os import listdir
from std.os.path import realpath
from std.pathlib import Path
from std.sys import argv

from async_rt.runtime.tcp_stream import TcpListener
from crypto import system_entropy
from libc.at_calls import MkdirAnswer, at_cwd, fchmodat, mkdirat, symlinkat
from runtime_paths import data_path, test_tmpdir
from supervisor import ChildSpec, Supervisor

comptime MY_USER = "komira"
comptime MY_DATABASE = "komira"
comptime _GUARD_MS = 120000
comptime _MAX_ROUNDS = 4000
comptime _READY = "ready for connections"
comptime _SIGTERM: Int32 = 15

comptime INTEGRATION_DATA = "src/db_source_mysql/integration/"
comptime TLS_FIXTURES = "src/http_core/tests/fixtures/tls/"


def flag(name: String) raises -> String:
    """The value of `--<name>=<value>` among the test's arguments (BUCK passes
    them, each a path), made absolute."""
    var want = "--" + name + "="
    var args = argv()
    for i in range(1, len(args)):
        var a = String(args[i])
        if a.startswith(want):
            return realpath(String(a[byte = want.byte_length() :]))
    raise Error(
        "missing flag " + want + "<path> (the mojo_test's args in BUCK give it)"
    )


def flag_paths(name: String) raises -> List[String]:
    """The `:`-separated paths of `--<name>=<a>:<b>:...`, each made absolute."""
    var want = "--" + name + "="
    var args = argv()
    for i in range(1, len(args)):
        var a = String(args[i])
        if a.startswith(want):
            var paths = List[String]()
            for part in String(a[byte = want.byte_length() :]).split(":"):
                paths.append(realpath(String(part)))
            return paths^
    raise Error(
        "missing flag " + want + "<paths> (the mojo_test's args in BUCK give it)"
    )


def _mkdir(path: String) raises:
    if mkdirat(at_cwd(), path, 0o700) != MkdirAnswer.MADE:
        raise Error("test: " + path + " exists already")
    fchmodat(at_cwd(), path, 0o700)


def _copy(source: String, dest: String, mode: Int) raises:
    Path(dest).write_bytes(Span(Path(source).read_bytes()))
    fchmodat(at_cwd(), dest, mode)


def _hex(bytes: Span[UInt8, _]) -> String:
    comptime DIGITS = "0123456789ABCDEF"
    var out = String("")
    for b in bytes:
        out += DIGITS[byte = Int(b >> 4)]
        out += DIGITS[byte = Int(b & 0x0F)]
    return out^


def _run_password() raises -> String:
    """A password for this run only: 16 bytes of the system's random source,
    as hex. Nothing is committed, and the server dies with the run."""
    var raw = List[UInt8](length=16, fill=0)
    system_entropy(Span(raw))
    return "it-" + _hex(Span(raw))


def _free_loopback_port() raises -> UInt16:
    """A port the kernel chose for a loopback listener, closed again before
    the server binds it (the server reads a port of 0 as its default)."""
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(1))
    var port = listener.local_port()
    _ = listener^
    return port


def _run(var spec: ChildSpec, what: String) raises -> Tuple[Int, String]:
    """Run `spec` to its exit; returns its exit status and its standard output
    and error. A start failure raises."""
    var child = Supervisor()
    if child.spawn(spec) < 0:
        raise Error("test: " + what + " did not start")
    var out = child.drain_both(child.stdout_fd(), child.stderr_fd())
    var exit = child.wait_exit()
    var log = out[0].copy()
    log += out[1]
    return (Int(exit.shell_code), log^)


def _run_to_exit(var spec: ChildSpec, what: String) raises -> String:
    """Run `spec` to its exit; returns its standard output and error. A start
    failure or a nonzero exit raises with both."""
    var ran = _run(spec^, what)
    if ran[0] != 0:
        raise Error(
            "test: " + what + " exited with status " + String(ran[0]) + ":\n" + ran[1]
        )
    return ran[1].copy()


def _env(libs: String, home: String) -> List[String]:
    var env = List[String]()
    env.append("HOME=" + home)
    env.append("LC_ALL=C")
    env.append("LD_LIBRARY_PATH=" + libs)
    env.append("PATH=/usr/bin:/bin")
    env.append("TZ=UTC")
    return env^


def _init_sql(password: String) raises -> String:
    """The init file: the run's login, then setup.sql. The password is hex
    after `it-`, so it needs no quoting."""
    return (
        "CREATE USER '"
        + MY_USER
        + "'@'127.0.0.1' IDENTIFIED WITH caching_sha2_password BY '"
        + password
        + "' REQUIRE SSL;\n\nGRANT ALL ON "
        + MY_DATABASE
        + ".* TO '"
        + MY_USER
        + "'@'127.0.0.1';\n\n"
        + Path(data_path(INTEGRATION_DATA + "setup.sql")).read_text()
    )


struct MyServer(Movable):
    """The running server, and what a reader needs to log in to it."""

    var child: Supervisor
    var port: UInt16
    var password: String
    var dir: String
    var log: String

    def __init__(
        out self,
        var child: Supervisor,
        port: UInt16,
        var password: String,
        var dir: String,
        var log: String,
    ):
        self.child = child^
        self.port = port
        self.password = password^
        self.dir = dir^
        self.log = log^

    @staticmethod
    def _server_args(root: String, data: String) raises -> List[String]:
        """The flags every run of the program takes: no option file, and each
        directory it reads."""
        var share = flag("server-share") + "/mysql"
        var args: List[String] = [
            "--no-defaults",
            "--basedir=" + root,
            "--datadir=" + data,
            "--lc-messages-dir=" + share,
            "--character-sets-dir=" + share + "/charsets",
            "--plugin-dir=" + root + "/lib/plugin",
        ]
        return args^

    @staticmethod
    def start() raises -> MyServer:
        var dir = test_tmpdir()
        var root = dir + "/my"
        _mkdir(root)
        _mkdir(root + "/bin")
        _mkdir(dir + "/home")
        _copy(flag("server-bin") + "/bin/mysqld", root + "/bin/mysqld", 0o755)
        # lib/: a link to every library of the pinned packages.
        var libs = root + "/lib"
        _mkdir(libs)
        for ref lib_dir in flag_paths("server-libs"):
            for ref entry in listdir(lib_dir):
                symlinkat(lib_dir + "/" + entry, at_cwd(), libs + "/" + entry)
        var env = _env(libs, dir + "/home")

        var password = _run_password()
        var init = dir + "/init.sql"
        Path(init).write_text(_init_sql(password))
        fchmodat(at_cwd(), init, 0o600)
        var data = dir + "/data"
        var common = MyServer._server_args(root, data)
        var initialize = ChildSpec(root + "/bin/mysqld")
        for ref a in common:
            initialize.with_arg(a)
        initialize.with_arg("--initialize-insecure")
        initialize.with_arg("--init-file=" + init)
        initialize.set_env(env.copy())
        initialize.set_cwd(dir)
        _ = _run_to_exit(initialize^, "mysqld --initialize-insecure")

        var cert = dir + "/server.crt"
        var key = dir + "/server.key"
        var ca = dir + "/ca.crt"
        _copy(data_path(TLS_FIXTURES + "leaf_cert.pem"), cert, 0o600)
        _copy(data_path(TLS_FIXTURES + "leaf_key.pem"), key, 0o600)
        _copy(data_path(TLS_FIXTURES + "root_ca.pem"), ca, 0o600)

        var port = _free_loopback_port()
        var spec = ChildSpec(root + "/bin/mysqld")
        for ref a in common:
            spec.with_arg(a)
        var server_args: List[String] = [
            "--bind-address=127.0.0.1",
            "--port=" + String(Int(port)),
            "--socket=mysqld.sock",
            "--pid-file=mysqld.pid",
            "--mysqlx=OFF",
            "--disable-log-bin",
            "--require-secure-transport=ON",
            "--ssl-ca=" + ca,
            "--ssl-cert=" + cert,
            "--ssl-key=" + key,
            "--default-time-zone=+00:00",
        ]
        for ref a in server_args:
            spec.with_arg(a)
        spec.set_env(env^)
        spec.set_cwd(dir)
        spec.set_own_process_group()
        var child = Supervisor()
        if child.spawn(spec) < 0:
            raise Error("test: the mysql server did not start")
        _ = child.set_nonblocking(child.stderr_fd())
        var log = String("")
        var rounds = 0
        while not (_READY in log):
            rounds += 1
            if rounds > _MAX_ROUNDS:
                raise Error("test: the server never said it was ready:\n" + log)
            if child.wait_readable(child.stderr_fd(), _GUARD_MS) != 1:
                raise Error("test: the server went quiet before it was ready:\n" + log)
            var chunk = child.read_available(child.stderr_fd())
            log += chunk.text
            if chunk.eof or chunk.error:
                raise Error("test: the server exited before it was ready:\n" + log)
        return MyServer(child^, port, password^, dir^, log^)

    def stop(mut self) raises:
        """A clean shutdown (SIGTERM to the server's process group)."""
        _ = self.child.terminate_with(_SIGTERM, _GUARD_MS, False)

    def _duckdb_spec(self, out_dir: String, sql: List[String]) raises -> ChildSpec:
        """The pinned DuckDB with its mysql extension, the server attached as
        `my` (read only, TLS verified against the test root, the run's
        login), in `out_dir`, then `sql`'s arguments. The extension's settings
        are its defaults: its session's time zone is the server's, UTC."""
        var spec = ChildSpec(flag("duckdb"))
        var attach = (
            "ATTACH 'host=127.0.0.1 port="
            + String(Int(self.port))
            + " db="
            + MY_DATABASE
            + " user="
            + MY_USER
            + " passwd="
            + self.password
            + " ssl_mode=verify_identity ssl_ca="
            + data_path(TLS_FIXTURES + "root_ca.pem")
            + "' AS my (TYPE mysql, READ_ONLY)"
        )
        var args: List[String] = [
            "-no-init", "-batch", "-bail",
            "-cmd", "SET autoinstall_known_extensions = false",
            "-cmd", "SET autoload_known_extensions = false",
            "-cmd", "SET threads = 1",
            "-cmd", "SET TimeZone = 'UTC'",
            "-cmd", "LOAD '" + flag("duckdb-mysql") + "'",
            "-cmd", attach,
        ]
        for ref a in args:
            spec.with_arg(a)
        for ref a in sql:
            spec.with_arg(a)
        spec.with_arg(":memory:")
        spec.set_env(_env(flag("duckdb-libs"), self.dir + "/home"))
        spec.set_cwd(out_dir)
        return spec^

    def duckdb(self, out_dir: String) raises:
        """Run duckdb_answers.sql against the server in `out_dir`, which holds
        its answers after."""
        _mkdir(out_dir)
        var sql: List[String] = [
            "-f", data_path(INTEGRATION_DATA + "duckdb_answers.sql")
        ]
        _ = _run_to_exit(self._duckdb_spec(out_dir, sql), "duckdb")

    def duckdb_refusal(self, out_dir: String, query: String) raises -> String:
        """The output of DuckDB running `query` against the server, which must
        fail: a run that succeeds fails the test."""
        var sql: List[String] = ["-c", query]
        var ran = _run(self._duckdb_spec(out_dir, sql), "duckdb")
        if ran[0] == 0:
            raise Error("test: duckdb read without an error: " + query)
        return ran[1].copy()
