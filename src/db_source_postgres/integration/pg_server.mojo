# =============================================================================
# db_source_postgres/integration/pg_server.mojo — the pinned PostgreSQL
# server (//third_party/postgresql) run in the test's scratch directory, and
# the pinned DuckDB (//third_party/duckdb) with its postgres extension run
# against it, for //src/db_source_postgres:db_source_postgres_integration.
#
# `PgServer.start()`:
#
#   1. makes the server's tree in the scratch directory: copies of
#      bin/initdb and bin/postgres, beside them lib/, a link to each pinned
#      library and module, and share/, a link to the pinned share files (the
#      server finds both relative to its own program, after resolving the
#      program's links);
#   2. runs `initdb` with the superuser `komira` under a password drawn from
#      the system's random source for this run, SCRAM-SHA-256 for every
#      login, UTF-8 and the C locale;
#   3. runs setup.sql in single-user mode (`postgres --single -j`), so the
#      tables exist before any connection is accepted, and fails on the
#      first `ERROR` it reports;
#   4. allows only TLS logins from 127.0.0.1 (`hostssl` in pg_hba.conf) and
#      starts the server on 127.0.0.1 with TLS on, http_core's throwaway leaf
#      certificate (issued by http_core's test root, naming `localhost` and
#      127.0.0.1) as its certificate, on a port the kernel chose for a
#      listener the test closed just before, and no Unix socket;
#   5. reads the server's log until it says it accepts connections.
#
# The server's time zone is `UTC0`: the conda-forge build names a zoneinfo
# directory of its build machine, so named zones are unknown to it; a POSIX
# zone needs none. The binary COPY carries instants, so no value depends on it.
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

comptime PG_SUPERUSER = "komira"
comptime PG_DATABASE = "postgres"
comptime _GUARD_MS = 120000
comptime _MAX_ROUNDS = 4000
comptime _READY = "database system is ready to accept connections"
comptime _SIGINT: Int32 = 2

comptime INTEGRATION_DATA = "src/db_source_postgres/integration/"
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
    the server binds it (the server takes no port 0)."""
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(1))
    var port = listener.local_port()
    _ = listener^
    return port


def _run_to_exit(
    var spec: ChildSpec, what: String, stdin: String = ""
) raises -> String:
    """Run `spec` to its exit with `stdin` as its standard input; returns its
    standard output and error. A start failure or a nonzero exit raises with
    both."""
    if len(stdin.as_bytes()) > 0:
        spec.set_stdin_pipe()
    var child = Supervisor()
    if child.spawn(spec) < 0:
        raise Error("test: " + what + " did not start")
    if len(stdin.as_bytes()) > 0:
        if child.write_stdin(stdin) < 0:
            raise Error("test: " + what + " did not take its input")
        child.close_stdin()
    var out = child.drain_both(child.stdout_fd(), child.stderr_fd())
    var exit = child.wait_exit()
    var log = out[0].copy()
    log += out[1]
    if exit.exit_code != 0:
        raise Error(
            "test: "
            + what
            + " exited with status "
            + String(exit.shell_code)
            + ":\n"
            + log
        )
    return log^


def _env(libs: String, home: String) -> List[String]:
    var env = List[String]()
    env.append("HOME=" + home)
    env.append("LC_ALL=C")
    env.append("LD_LIBRARY_PATH=" + libs)
    env.append("PATH=/usr/bin:/bin")
    env.append("TZ=UTC")
    return env^


struct PgServer(Movable):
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
    def start() raises -> PgServer:
        var dir = test_tmpdir()
        var root = dir + "/pg"
        _mkdir(root)
        _mkdir(root + "/bin")
        _mkdir(dir + "/home")
        var bin = flag("server-bin") + "/bin/"
        _copy(bin + "initdb", root + "/bin/initdb", 0o755)
        _copy(bin + "postgres", root + "/bin/postgres", 0o755)
        # lib/: a link to every library and module of the pinned packages.
        var libs = root + "/lib"
        _mkdir(libs)
        for ref lib_dir in flag_paths("server-libs"):
            for ref entry in listdir(lib_dir):
                symlinkat(lib_dir + "/" + entry, at_cwd(), libs + "/" + entry)
        symlinkat(flag("server-share"), at_cwd(), root + "/share")
        var env = _env(libs, dir + "/home")

        var password = _run_password()
        var pwfile = dir + "/pwfile"
        Path(pwfile).write_text(password)
        fchmodat(at_cwd(), pwfile, 0o600)
        var data = dir + "/data"
        var initdb = ChildSpec(root + "/bin/initdb")
        var initdb_args: List[String] = [
            "-D", data, "-U", PG_SUPERUSER, "-A", "scram-sha-256",
            "--pwfile=" + pwfile, "-E", "UTF8", "--locale=C", "--no-sync",
        ]
        for ref a in initdb_args:
            initdb.with_arg(a)
        initdb.set_env(env.copy())
        initdb.set_cwd(dir)
        _ = _run_to_exit(initdb^, "initdb")

        var single = ChildSpec(root + "/bin/postgres")
        var single_args: List[String] = [
            "--single", "-j", "-D", data, "-c", "timezone=UTC0",
            "-c", "log_timezone=UTC0", PG_DATABASE,
        ]
        for ref a in single_args:
            single.with_arg(a)
        single.set_env(env.copy())
        single.set_cwd(dir)
        var setup = Path(data_path(INTEGRATION_DATA + "setup.sql")).read_text()
        var single_log = _run_to_exit(single^, "postgres --single", setup)
        if "ERROR:" in single_log:
            raise Error("test: setup.sql failed in single-user mode:\n" + single_log)

        Path(data + "/pg_hba.conf").write_text(
            "hostssl all all 127.0.0.1/32 scram-sha-256\n"
        )
        var cert = dir + "/server.crt"
        var key = dir + "/server.key"
        _copy(data_path(TLS_FIXTURES + "leaf_cert.pem"), cert, 0o600)
        _copy(data_path(TLS_FIXTURES + "leaf_key.pem"), key, 0o600)

        var port = _free_loopback_port()
        var spec = ChildSpec(root + "/bin/postgres")
        var server_args: List[String] = [
            "-D", data, "-h", "127.0.0.1", "-p", String(Int(port)),
            "-c", "unix_socket_directories=", "-c", "ssl=on",
            "-c", "ssl_cert_file=" + cert, "-c", "ssl_key_file=" + key,
            "-c", "timezone=UTC0", "-c", "log_timezone=UTC0",
            "-c", "fsync=off",
        ]
        for ref a in server_args:
            spec.with_arg(a)
        spec.set_env(env^)
        spec.set_cwd(dir)
        spec.set_own_process_group()
        var child = Supervisor()
        if child.spawn(spec) < 0:
            raise Error("test: the postgres server did not start")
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
        return PgServer(child^, port, password^, dir^, log^)

    def stop(mut self) raises:
        """A fast shutdown (SIGINT to the server's process group)."""
        _ = self.child.terminate_with(_SIGINT, _GUARD_MS, False)

    def duckdb(self, out_dir: String) raises:
        """Run duckdb_answers.sql in the pinned DuckDB with its postgres
        extension, the server attached as `pg` (read only, TLS required, the
        superuser's login), in `out_dir`, which holds its answers after."""
        _mkdir(out_dir)
        var spec = ChildSpec(flag("duckdb"))
        var attach = (
            "ATTACH 'host=127.0.0.1 port="
            + String(Int(self.port))
            + " dbname="
            + PG_DATABASE
            + " user="
            + PG_SUPERUSER
            + " password="
            + self.password
            + " sslmode=require' AS pg (TYPE postgres, READ_ONLY)"
        )
        var args: List[String] = [
            "-no-init", "-batch", "-bail",
            "-cmd", "SET autoinstall_known_extensions = false",
            "-cmd", "SET autoload_known_extensions = false",
            "-cmd", "SET threads = 1",
            "-cmd", "SET TimeZone = 'UTC'",
            "-cmd", "LOAD '" + flag("duckdb-postgres") + "'",
            "-cmd", attach,
            "-f", data_path(INTEGRATION_DATA + "duckdb_answers.sql"),
            ":memory:",
        ]
        for ref a in args:
            spec.with_arg(a)
        spec.set_env(_env(flag("duckdb-libs"), self.dir + "/home"))
        spec.set_cwd(out_dir)
        _ = _run_to_exit(spec^, "duckdb")
