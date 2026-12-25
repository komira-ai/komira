// Datagram sockets: IPv4 UDP sockets bound to an address, and optionally to
// an interface, with broadcast; and one datagram sent to an AF_UNIX datagram
// socket, at a path or (on Linux) an abstract name. The C of
// libc.udp_socket and libc.unix_datagram.
//
// Every function returns its result, or -errno on failure (read right after
// the failing call, a call a signal interrupted made again), so the Mojo side
// names the error without reading errno itself. Every socket made here is
// close-on-exec. Every pointer argument is a buffer the caller owns for the
// duration of the call (the bytes to send or receive, a name with its length,
// the two slots an address is written to); none is kept past the call. A
// descriptor returned is the caller's to close.
//
// Addresses cross the boundary as integers: an IPv4 address as its 32 bits in
// host order (127.0.0.1 is 0x7F000001) and a port in host order; this file
// turns them to network order.

#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1  // SOCK_CLOEXEC, SOCK_NONBLOCK, MSG_NOSIGNAL, SO_BINDTODEVICE
#endif
#endif
#if defined(__APPLE__)
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#endif
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <netinet/in.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#if defined(__APPLE__)
#define KOMIRA_DGRAM_SEND_FLAGS 0
#else
#define KOMIRA_DGRAM_SEND_FLAGS MSG_NOSIGNAL
#endif

// Close `fd` and answer -e: the errno of the failure that made the caller
// give up, whatever close does to errno.
static long long close_and_fail(int fd, int e) {
    close(fd);
    return -(long long)e;
}

// A new socket of `domain` and `type`, close-on-exec, and non-blocking when
// `nonblocking`; the descriptor, or -1 with errno. On macOS, which has no
// SOCK_CLOEXEC, the flags are set with fcntl, and SO_NOSIGPIPE stands for
// MSG_NOSIGNAL.
static int dgram_socket(int domain, int nonblocking) {
#if defined(__APPLE__)
    int fd = socket(domain, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    int one = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)) != 0 ||
        (nonblocking && fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != 0)) {
        int e = errno;
        close(fd);
        errno = e;
        return -1;
    }
    return fd;
#else
    return socket(domain, SOCK_DGRAM | SOCK_CLOEXEC | (nonblocking ? SOCK_NONBLOCK : 0), 0);
#endif
}

// The IPv4 socket address of `addr` and `port`, both in host order.
static struct sockaddr_in inet_address(uint32_t addr, int port) {
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
#if defined(__APPLE__)
    sa.sin_len = (unsigned char)sizeof(sa);
#endif
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr.s_addr = htonl(addr);
    return sa;
}

// Writes the address and port of an IPv4 socket address, in host order, to
// `out[0]` and `out[1]`; another family writes 0 and 0.
static void write_inet(const struct sockaddr_in *sa, socklen_t len, long long *out) {
    if (len >= (socklen_t)sizeof(*sa) && sa->sin_family == AF_INET) {
        out[0] = (long long)ntohl(sa->sin_addr.s_addr);
        out[1] = (long long)ntohs(sa->sin_port);
    } else {
        out[0] = 0;
        out[1] = 0;
    }
}

// ---------------------------------------------------------------------------
// UDP over IPv4.
// ---------------------------------------------------------------------------

// A blocking UDP socket bound to `addr`:`port`. A named port (not 0) gets
// SO_REUSEADDR, so it is shared with another socket bound to it at another
// address; port 0 takes the port the kernel chooses and shares it with no
// other socket. `broadcast` sets SO_BROADCAST. When `ifname_len` > 0 the
// socket takes only the packets of the interface named by the `ifname_len`
// bytes at `ifname` (SO_BINDTODEVICE; Linux only: macOS answers -ENOSYS
// before any socket is made). The descriptor, or -errno.
int komira_udp_bind(uint32_t addr, int port, int broadcast, const char *ifname,
                    long long ifname_len) {
#if !defined(__linux__)
    if (ifname_len > 0) return -ENOSYS;
#endif
    int fd = dgram_socket(AF_INET, 0);
    if (fd < 0) return -errno;
    int one = 1;
    if (port != 0 &&
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one)) != 0)
        return (int)close_and_fail(fd, errno);
#if defined(__linux__)
    if (ifname_len > 0) {
        char name[IFNAMSIZ];
        if (ifname_len >= IFNAMSIZ) return (int)close_and_fail(fd, EINVAL);
        memset(name, 0, sizeof(name));
        memcpy(name, ifname, (size_t)ifname_len);
        if (setsockopt(fd, SOL_SOCKET, SO_BINDTODEVICE, name,
                       (socklen_t)ifname_len) != 0)
            return (int)close_and_fail(fd, errno);
    }
#else
    (void)ifname;
#endif
    if (broadcast &&
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, sizeof(one)) != 0)
        return (int)close_and_fail(fd, errno);
    struct sockaddr_in sa = inet_address(addr, port);
    if (bind(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0)
        return (int)close_and_fail(fd, errno);
    return fd;
}

// The address and port `fd` is bound to, in host order, into `out[0]` and
// `out[1]`; 0, or -errno.
int komira_udp_local(int fd, long long *out) {
    struct sockaddr_in sa;
    socklen_t len = sizeof(sa);
    memset(&sa, 0, sizeof(sa));
    if (getsockname(fd, (struct sockaddr *)&sa, &len) != 0) return -errno;
    write_inet(&sa, len, out);
    return 0;
}

// One datagram of the `len` bytes at `buf` from `fd` to `addr`:`port`; the
// bytes sent, or -errno.
long long komira_udp_send_to(int fd, const void *buf, unsigned long len,
                             uint32_t addr, int port) {
    struct sockaddr_in sa = inet_address(addr, port);
    for (;;) {
        ssize_t k = sendto(fd, buf, (size_t)len, KOMIRA_DGRAM_SEND_FLAGS,
                           (struct sockaddr *)&sa, sizeof(sa));
        if (k >= 0) return (long long)k;
        if (errno != EINTR) return -(long long)errno;
    }
}

// One datagram into `buf`: at most `len` bytes (and at most INT_MAX), the
// rest of a longer datagram dropped. The sender's address and port, in host
// order, go to `from[0]` and `from[1]`. The bytes received, or -errno.
long long komira_udp_recv_from(int fd, void *buf, unsigned long len,
                               long long *from) {
    if (len > 0x7fffffffUL) len = 0x7fffffffUL;
    for (;;) {
        struct sockaddr_in sa;
        socklen_t sa_len = sizeof(sa);
        memset(&sa, 0, sizeof(sa));
        ssize_t k = recvfrom(fd, buf, (size_t)len, 0, (struct sockaddr *)&sa,
                             &sa_len);
        if (k >= 0) {
            write_inet(&sa, sa_len, from);
            return (long long)k;
        }
        if (errno != EINTR) return -(long long)errno;
    }
}

// ---------------------------------------------------------------------------
// AF_UNIX datagrams.
// ---------------------------------------------------------------------------

// Fill `addr` for the `n` bytes at `name`: a path, or with `abstract` a
// Linux abstract name (a NUL byte, then the name, no terminator). 0, or
// -EINVAL for an empty name, -ENAMETOOLONG for one that does not fit
// `sun_path`, -ENOSYS for an abstract name where the platform has none.
static int unix_dgram_address(const char *name, unsigned long n, int abstract,
                              struct sockaddr_un *addr, socklen_t *len) {
    if (n == 0) return -EINVAL;
#if !defined(__linux__)
    if (abstract) return -ENOSYS;
#endif
    // A path needs room for its terminating NUL, an abstract name for its
    // leading one.
    if (n >= sizeof(addr->sun_path)) return -ENAMETOOLONG;
    memset(addr, 0, sizeof(*addr));
    addr->sun_family = AF_UNIX;
    if (abstract) {
        memcpy(addr->sun_path + 1, name, (size_t)n);
        *len = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + n);
    } else {
        memcpy(addr->sun_path, name, (size_t)n);
        *len = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + n + 1);
    }
#if defined(__APPLE__)
    addr->sun_len = (unsigned char)*len;
#endif
    return 0;
}

// A blocking AF_UNIX datagram socket bound to the address of `name` (see
// unix_dgram_address). A file already at a path is refused (-EADDRINUSE),
// never removed. The descriptor, or -errno.
int komira_unix_dgram_bind(const char *name, unsigned long n, int abstract) {
    struct sockaddr_un addr;
    socklen_t len;
    int rc = unix_dgram_address(name, n, abstract, &addr, &len);
    if (rc != 0) return rc;
    int fd = dgram_socket(AF_UNIX, 0);
    if (fd < 0) return -errno;
    if (bind(fd, (struct sockaddr *)&addr, len) != 0)
        return (int)close_and_fail(fd, errno);
    return fd;
}

// One datagram of the `len` bytes at `buf` to the socket at the address of
// `name` (see unix_dgram_address), from a new unbound socket that is closed
// at once. The send never waits: a receiver whose queue is full answers
// -EAGAIN. The bytes sent, or -errno.
long long komira_unix_dgram_send(const char *name, unsigned long n,
                                 int abstract, const void *buf,
                                 unsigned long len) {
    struct sockaddr_un addr;
    socklen_t addr_len;
    int rc = unix_dgram_address(name, n, abstract, &addr, &addr_len);
    if (rc != 0) return rc;
    int fd = dgram_socket(AF_UNIX, 1);
    if (fd < 0) return -(long long)errno;
    for (;;) {
        ssize_t k = sendto(fd, buf, (size_t)len, KOMIRA_DGRAM_SEND_FLAGS,
                           (struct sockaddr *)&addr, addr_len);
        if (k >= 0) {
            close(fd);
            return (long long)k;
        }
        if (errno != EINTR) return close_and_fail(fd, errno);
    }
}
