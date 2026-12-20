# =============================================================================
# komira_corpus_answer/_bignat.mojo -- a small unsigned big integer.
# =============================================================================
#
# Only what the answer writer needs to decide exactly: the FLOAT digit search
# (corpus_float32_digits compares multiples of powers of two and of ten) and
# the digits of a 128 or 256-bit decimal. Limbs are base 2^32, little-endian,
# with no zero limb at the top (zero is the empty list).
# =============================================================================

comptime _MASK32: UInt64 = 0xFFFFFFFF
# 5^13 is the largest power of five below 2^32.
comptime _POW5_13: UInt32 = 1220703125


struct BigNat(Copyable, Movable):
    """An unsigned integer of any size; see the module header."""

    var limbs: List[UInt32]

    def __init__(out self):
        """Zero."""
        self.limbs = List[UInt32]()

    @staticmethod
    def from_u64(v: UInt64) -> BigNat:
        var b = BigNat()
        b.limbs.append(UInt32(v & _MASK32))
        b.limbs.append(UInt32(v >> 32))
        b._trim()
        return b^

    @staticmethod
    def from_u32_limbs(var limbs: List[UInt32]) -> BigNat:
        """From little-endian base-2^32 limbs (zero limbs at the top are
        dropped)."""
        var b = BigNat()
        b.limbs = limbs^
        b._trim()
        return b^

    def _trim(mut self):
        while len(self.limbs) > 0 and self.limbs[len(self.limbs) - 1] == 0:
            _ = self.limbs.pop()

    def is_zero(self) -> Bool:
        return len(self.limbs) == 0

    def mul_small(mut self, m: UInt32):
        """Multiply by `m` (not zero)."""
        var carry: UInt64 = 0
        for i in range(len(self.limbs)):
            var p = UInt64(self.limbs[i]) * UInt64(m) + carry
            self.limbs[i] = UInt32(p & _MASK32)
            carry = p >> 32
        if carry != 0:
            self.limbs.append(UInt32(carry))

    def divmod_small(mut self, d: UInt32) -> UInt32:
        """Divide in place by `d` (> 0); return the remainder."""
        var rem: UInt64 = 0
        var i = len(self.limbs) - 1
        while i >= 0:
            var cur = (rem << 32) | UInt64(self.limbs[i])
            self.limbs[i] = UInt32(cur // UInt64(d))
            rem = cur % UInt64(d)
            i -= 1
        self._trim()
        return UInt32(rem)

    def sub(mut self, other: BigNat):
        """Subtract `other` in place; `other` must not exceed self."""
        var borrow: UInt64 = 0
        for i in range(len(self.limbs)):
            var o: UInt64 = 0
            if i < len(other.limbs):
                o = UInt64(other.limbs[i])
            # 2^32 + a - o - borrow is in [1, 2^33); bit 32 is clear on a borrow.
            var d = UInt64(self.limbs[i]) + 0x100000000 - o - borrow
            self.limbs[i] = UInt32(d & _MASK32)
            borrow = 1 - (d >> 32)
        self._trim()

    def mul_pow5(mut self, k: Int):
        """Multiply by 5^k (k >= 0)."""
        var left = k
        while left >= 13:
            self.mul_small(_POW5_13)
            left -= 13
        for _ in range(left):
            self.mul_small(5)

    def shl(mut self, k: Int):
        """Multiply by 2^k (k >= 0; less is no change)."""
        if k <= 0:
            return
        var words = k // 32
        var bits = k % 32
        var shifted = List[UInt32](capacity=len(self.limbs) + words + 1)
        for _ in range(words):
            shifted.append(0)
        var carry: UInt32 = 0
        for i in range(len(self.limbs)):
            var v = self.limbs[i]
            shifted.append((v << UInt32(bits)) | carry)
            # A shift by 32 would be no shift at all: take the bits in two.
            carry = (v >> 1) >> UInt32(31 - bits)
        shifted.append(carry)
        self.limbs = shifted^
        self._trim()

    def cmp(self, other: BigNat) -> Int:
        """-1, 0 or 1 as self <, ==, > other."""
        var a = len(self.limbs)
        var b = len(other.limbs)
        if a != b:
            if a > b:
                return 1
            return -1
        var i = a - 1
        while i >= 0:
            var x = self.limbs[i]
            var y = other.limbs[i]
            if x != y:
                if x > y:
                    return 1
                return -1
            i -= 1
        return 0

    def to_decimal(self) -> String:
        """Base-10 digits, no sign, no leading zero ("0" for zero)."""
        var work = self.copy()
        var chunks = List[UInt32]()
        while not work.is_zero():
            chunks.append(work.divmod_small(1000000000))
        if len(chunks) == 0:
            return String("0")
        var res = String(chunks[len(chunks) - 1])
        var i = len(chunks) - 2
        while i >= 0:
            var s = String(chunks[i])
            for _ in range(9 - s.byte_length()):
                res += "0"
            res += s
            i -= 1
        return res
