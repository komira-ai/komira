// listen() for the bssl tool: the call itself, then, once the socket listens,
// one line on stderr, `Listening on port <n>`, n the port it is bound to.
//
// `bssl s_server` prints nothing until it has accepted a connection (aws-lc
// 1.39.0, tool/server.cc: its first line is `Connected.` or an error), so a
// test that starts it has nothing to wait for before it connects. Linked into
// :bssl, this definition takes the place of glibc's for the tool's one caller,
// Listener::Init (tool/transport_common.cc), which binds the dual-stack
// wildcard on the `-accept` port and then listens. The line is printed after
// listen() returned, so a connection made once it is read is queued, never
// refused; and it names the port the kernel picked under `-accept 0`. It has
// the shape of the CPython peer's (src/tests/e2e/komira_tls_interop_e2e,
// cpython.mojo, `listening_port`), which reads both.
//
// A listen() that fails prints nothing and returns as glibc's does. s_server
// ignores the result, its accept() on the socket then fails, and it exits:
// the test sees the peer exit without the line.

#define _GNU_SOURCE

#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

int listen(int fd, int backlog) {
    // syscall() returns -1 and sets errno on failure, as listen() does.
    if (syscall(SYS_listen, fd, backlog) != 0) {
        return -1;
    }
    struct sockaddr_storage addr;
    socklen_t len = sizeof(addr);
    if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0) {
        perror("listen: getsockname");
        return 0;
    }
    unsigned port;
    if (addr.ss_family == AF_INET6) {
        port = ntohs(((const struct sockaddr_in6 *)&addr)->sin6_port);
    } else if (addr.ss_family == AF_INET) {
        port = ntohs(((const struct sockaddr_in *)&addr)->sin_port);
    } else {
        return 0;
    }
    fprintf(stderr, "Listening on port %u\n", port);
    fflush(stderr);
    return 0;
}
