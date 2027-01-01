# =============================================================================
# ip_addr.addr — the IP address and socket address value types
# =============================================================================
# `IpAddr` (an IPv4 or IPv6 address with its family tag) and `SockAddr` (an
# address and a port), and the constants they are built from. Values only: no
# system call, no allocation.
# =============================================================================

from std.sys.info import CompilationTarget


comptime _AF_INET: Int32 = Int32(2)        # AF_INET == 2 on BOTH glibc + BSD/Darwin
comptime _AF_INET6: Int32 = (               # Linux 10; BSD/Darwin 30
    Int32(30) if CompilationTarget.is_macos() else Int32(10)
)

# 127.0.0.1 packed as `IpAddr.v4_be` packs an address: the first octet (127)
# in the lowest byte, so the UInt32's bytes in memory are the bytes on the
# wire. The same value as `async_rt`'s `inet_loopback_be()`, which a test of
# `tcp_dial` (the package that hands these addresses to async_rt) holds; this
# package does not depend on async_rt.
comptime _INET_LOOPBACK_BE: UInt32 = UInt32(0x0100007F)


struct IpAddr(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """An IP address. `family` is AF_INET (2) or AF_INET6 (the platform's
    value: 10 on Linux, 30 on macOS). For AF_INET, `v4_be` holds the
    address in network byte order (the value the socket layer wants) and
    `v6` is zero; for AF_INET6, `v6` holds the 16 address bytes in network
    order and `v4_be` is 0. POD — `IpAddr(family, v4_be)` builds an IPv4
    address, `IpAddr.from_v6(bytes)` an IPv6 one."""

    var family: Int32  # AF_INET (2) or AF_INET6
    var v4_be: UInt32  # network-byte-order IPv4; 0 for IPv6
    var v6: SIMD[DType.uint8, 16]  # IPv6 bytes, network order; 0 for IPv4

    def __init__(out self, family: Int32, v4_be: UInt32):
        self.family = family
        self.v4_be = v4_be
        self.v6 = SIMD[DType.uint8, 16](0)

    @staticmethod
    def from_v6(v6: SIMD[DType.uint8, 16]) -> IpAddr:
        """The IPv6 address whose 16 bytes, in network order, are `v6`."""
        var ip = IpAddr(_AF_INET6, UInt32(0))
        ip.v6 = v6
        return ip

    @always_inline
    def is_ipv4(self) -> Bool:
        return self.family == _AF_INET

    @always_inline
    def is_ipv6(self) -> Bool:
        return self.family == _AF_INET6


struct SockAddr(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """An (IpAddr, port) pair — what a connect actually needs. `port` is host
    byte order (the socket layer's sockaddr_in_bytes converts to network byte
    order). POD — field-wise init: `SockAddr(ip, port)`."""

    var ip: IpAddr
    var port: UInt16

    def __init__(out self, ip: IpAddr, port: UInt16):
        self.ip = ip
        self.port = port
