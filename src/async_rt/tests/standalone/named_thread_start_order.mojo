# =============================================================================
# named_thread_start_order.mojo -- the start of a `NamedThread` writes
# nothing to the stack of its start once the starter may have returned
# =============================================================================
#
# `NamedThread.__init__` waits until the new thread gives its start signal
# (`Condvar.notify`). Whatever the new thread writes while it gives that
# signal must land in memory that outlives the starter's frame: the starter
# may return as soon as the signal is taken, and the stack its frame used is
# then the next call's. The last step of `notify` that can release the
# starter is the unlock of the condition variable's mutex; code after it in
# the new thread races with the starter's return.
#
# The case fixes the order of the two threads, with no timing in it. A
# supervisor thread, started first, serves a seccomp user-notification
# filter that the starting thread installs on itself before it starts the
# thread under test, which inherits it. The filter hands the supervisor
# every `futex` and `prctl` call of the two threads, and the supervisor:
#
#   1. holds the new thread's PR_SET_NAME (`_name_this_thread`) until the
#      starter waits for the signal (its futex wait on the signal's word);
#   2. holds the new thread's wake of that word (the condition variable's
#      signal), after making that wake itself, until the starter blocks on
#      the mutex the new thread still holds (its futex wait on another
#      word), so the new thread's unlock finds the mutex contended;
#   3. holds the new thread's wake of the mutex's word (the unlock's wake of
#      the starter), after making that wake itself, so the starter runs on
#      while the new thread stays stopped inside the unlock;
#   4. lets the new thread go only when the starter, after returning from
#      the start, has filled the stack the start used with a known word (a
#      64 KiB block of a function called at the same depth) and makes its
#      next call (the join's).
#
# Every other call of the two threads continues at once. So every write the
# new thread makes after the unlock lands after the starter has refilled
# that stack, and one into what was the starter's frame shows as a word of
# the block that changed. The supervisor checks the order it saw; a step it
# did not see fails the case by name.
#
# The filter needs the kernel's seccomp user notification (Linux 5.5 or
# later for the continue flag): a refusal fails the case and names it; it
# is never skipped. Linux only (the target in src/async_rt/BUCK).
#
# FFI-BOUNDARY: this file calls libc's `syscall` (`futex`, `seccomp`,
# `write`), `ioctl` (the listener's SECCOMP_IOCTL_NOTIF_RECV and _SEND),
# `prctl`, `uname`, `memset`, `gettid`, `sched_yield` and `_exit`. Each
# address passed, as a pointer or as an integer, is of memory this file
# owns and keeps alive until the call returns: the supervisor's notification
# and reply buffers (`notif`, `_Replies.resp`) and its refusal text
# (`_Refusal`), made before the filter exists and freed when the supervisor
# ends with the program; the filter program and its `sock_fprog` and the
# `utsname` buffer, locals held past their call; and the 64 KiB block of
# `_fill_then_join`'s frame. The kernel reads or fills each one during the
# call and keeps none: `seccomp` copies the program before it returns. The
# one address a call takes from another thread is the futex word in a held
# call's arguments, which `_futex_as` passes back to `futex` by value while
# that thread is stopped in the call, so the word is still allocated. The
# listener fd is the kernel's; the program's end closes it.
# =============================================================================

from std.ffi import external_call, get_errno
from std.memory import ArcPointer, stack_allocation
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal

from atomic_alias import AtomicI32, AtomicI64

from async_rt.runtime.named_thread import (
    NamedThread,
    ThreadBody,
    current_thread_name,
)


# System call numbers and seccomp constants of Linux <asm/unistd.h>,
# <linux/seccomp.h>, <linux/audit.h>, <linux/futex.h>, <linux/prctl.h>.
comptime _SYS_FUTEX = 202 if CompilationTarget.is_x86() else 98
comptime _SYS_PRCTL = 157 if CompilationTarget.is_x86() else 167
comptime _SYS_WRITE = 1 if CompilationTarget.is_x86() else 64
comptime _SYS_SECCOMP = 317 if CompilationTarget.is_x86() else 277
comptime _AUDIT_ARCH = UInt64(
    0xC000003E
) if CompilationTarget.is_x86() else UInt64(0xC00000B7)
comptime _PR_SET_NAME = 15
comptime _PR_SET_NO_NEW_PRIVS = 38
comptime _SECCOMP_SET_MODE_FILTER = 1
comptime _SECCOMP_FILTER_FLAG_NEW_LISTENER = 8
comptime _SECCOMP_RET_ALLOW = UInt64(0x7FFF0000)
comptime _SECCOMP_RET_USER_NOTIF = UInt64(0x7FC00000)
comptime _SECCOMP_USER_NOTIF_FLAG_CONTINUE = UInt64(1)
# _IOWR('!', 0, struct seccomp_notif) and _IOWR('!', 1, struct
# seccomp_notif_resp): 80 and 24 bytes.
comptime _IOCTL_NOTIF_RECV = 0xC0502100
comptime _IOCTL_NOTIF_SEND = 0xC0182101
comptime _FUTEX_CMD_MASK = 0x7F
comptime _FUTEX_WAIT = 0
comptime _FUTEX_WAKE = 1
comptime _FUTEX_WAIT_BITSET = 9
# BPF opcodes: ld w abs, jeq k, ret k.
comptime _BPF_LD_W_ABS = UInt64(0x20)
comptime _BPF_JEQ_K = UInt64(0x15)
comptime _BPF_RET_K = UInt64(0x06)

# 64 KiB of 8-byte words, far more than the frames of a start.
comptime _WORDS = 8192
comptime _FILL_BYTE: Int32 = 0x5A
comptime _FILL_WORD = UInt64(0x5A5A5A5A5A5A5A5A)
comptime _SPIN_LIMIT = 100_000_000
comptime _ROUNDS = 20

# What the supervisor has seen of the start, in order (`_Shared.step`).
comptime _STEP_NAME_HELD = 1  # the new thread's PR_SET_NAME is held
comptime _STEP_NAMED = 2  # the starter waits; PR_SET_NAME went on
comptime _STEP_SIGNAL_HELD = 3  # the signal's wake was made; thread held
comptime _STEP_SIGNALLED = 4  # the starter waits for the mutex; thread on
comptime _STEP_UNLOCK_HELD = 5  # the unlock's wake was made; thread held
comptime _STEP_DONE = 6  # the starter refilled the stack; thread on


struct _Shared(Movable):
    """What the starter and the supervisor share."""

    var ready: AtomicI32  # 1 once the supervisor allocated all it uses
    var listener: AtomicI64  # the filter's notification fd; -1 until made
    var starter_tid: AtomicI64
    var round: AtomicI32  # the start under way, from 1
    var filled: AtomicI32  # 1 once the starter refilled the stack
    var step: AtomicI32  # the last `_STEP_*` the supervisor reached

    def __init__(out self):
        self.ready = AtomicI32(Int32(0))
        self.listener = AtomicI64(Int64(-1))
        self.starter_tid = AtomicI64(Int64(0))
        self.round = AtomicI32(Int32(0))
        self.filled = AtomicI32(Int32(0))
        self.step = AtomicI32(Int32(0))


def _syscall(
    nr: Int64, a: Int64, b: Int64, c: Int64, d: Int64, e: Int64, f: Int64
) -> Int64:
    """`syscall(2)` with six register-sized arguments: the one signature
    every call of the symbol in this file uses (addresses go as integers)."""
    return external_call["syscall", Int64](nr, a, b, c, d, e, f)


def _ioctl(fd: Int64, request: Int, address: Int) -> Int32:
    """`ioctl(2)` with the address of its argument as an integer: the one
    signature both requests of this file use."""
    return external_call["ioctl", Int32](Int32(fd), request, Int64(address))


def _write_err(bytes: Span[UInt8, _]):
    """`write(2)` of `bytes` to stderr, at once and without allocating."""
    # SAFETY: `bytes` is borrowed for the call; the kernel reads that many
    # bytes of it and keeps no pointer.
    _ = _syscall(
        Int64(_SYS_WRITE),
        Int64(2),
        Int64(Int(bytes.unsafe_ptr())),
        Int64(len(bytes)),
        Int64(0),
        Int64(0),
        Int64(0),
    )


def _kernel_release() -> String:
    """The running kernel's release (`uname(2)`'s `release`), named in the
    refusals of the case."""
    # struct utsname: six fields of 65 bytes; `release` is the third.
    var uts = List[UInt8](length=390, fill=UInt8(0))
    # SAFETY: `uts` is 390 bytes, a `struct utsname`, used after the call;
    # the kernel fills it and keeps no pointer.
    _ = external_call["uname", Int32](Int64(Int(uts.unsafe_ptr())))
    var release = String()
    for i in range(65):
        if uts[130 + i] == UInt8(0):
            break
        release += chr(Int(uts[130 + i]))
    return release


struct _Refusal(Movable):
    """What the supervisor writes when the kernel refuses it, made before
    the filter exists: once it does, the supervisor must not allocate (the
    starter may be stopped in a held call while it holds an allocator
    lock), so the message is written from these bytes alone."""

    var prefix: List[UInt8]  # "...: kernel <release> refused, errno "
    var digits: List[UInt8]  # room for the errno's digits and a newline

    def __init__(out self):
        var text = (
            "named_thread_start_order: kernel "
            + _kernel_release()
            + " refused a seccomp notification call, errno "
        )
        self.prefix = List[UInt8](text.as_bytes())
        self.digits = List[UInt8](length=24, fill=UInt8(0))

    def fail(mut self, err: Int):
        """Writes the message with `err` and ends the program at once: the
        two threads wait on the supervisor, so nothing else could end the
        case."""
        var n = 0
        var v = err if err > 0 else 0
        # Digits, most significant first, then a newline.
        var div = 1
        while div * 10 <= v:
            div *= 10
        while div > 0:
            self.digits[n] = UInt8(48 + (v // div) % 10)
            n += 1
            div //= 10
        self.digits[n] = UInt8(10)
        n += 1
        _write_err(Span(self.prefix))
        _write_err(Span(self.digits)[:n])
        _ = external_call["_exit", NoneType](Int32(3))


def _yield():
    _ = external_call["sched_yield", Int32]()


def _is_wait(op: Int) -> Bool:
    var cmd = op & _FUTEX_CMD_MASK
    return cmd == _FUTEX_WAIT or cmd == _FUTEX_WAIT_BITSET


def _is_wake(op: Int) -> Bool:
    return (op & _FUTEX_CMD_MASK) == _FUTEX_WAKE


struct _Supervisor(ThreadBody):
    """Serves the filter's notifications for the rest of the program; see
    the file header for the order it holds the two threads to."""

    var shared: ArcPointer[_Shared]

    def __init__(out self, shared: ArcPointer[_Shared]):
        self.shared = shared

    def run(mut self) raises:
        # Everything the loop uses is made here, before the starter installs
        # the filter (it waits for `ready`).
        var replies = _Replies(_Refusal())
        # struct seccomp_notif: id; pid, flags; nr, arch; ip; args[6].
        var notif = List[UInt64](length=10, fill=UInt64(0))
        self.shared[].ready.store(Int32(1))
        var fd = Int64(-1)
        for _ in range(_SPIN_LIMIT):
            fd = self.shared[].listener.load()
            if fd >= Int64(0):
                break
            _yield()
        if fd < Int64(0):
            return
        var starter = self.shared[].starter_tid.load()
        var round = Int32(0)
        var thread = Int64(0)  # the thread under test, once seen
        var step = 0
        var held_id = UInt64(0)
        var held_val = Int64(0)
        # The futex words of the start: the one the starter waits on for the
        # signal, then the mutex it blocks on. 0 until the starter's wait.
        var signal_word = UInt64(0)
        var mutex_word = UInt64(0)
        replies.fd = fd
        while True:
            for i in range(len(notif)):
                notif[i] = UInt64(0)
            # SAFETY: `notif` is 80 bytes of this frame, the size the
            # request encodes; the kernel fills it and keeps no pointer.
            var rc = _ioctl(fd, _IOCTL_NOTIF_RECV, Int(notif.unsafe_ptr()))
            if rc != Int32(0):
                var err = Int(get_errno().value)
                if err != 4 and err != 2:  # EINTR; ENOENT: the caller left
                    replies.refusal.fail(err)
                continue
            var id = notif[0]
            var now = self.shared[].round.load()
            if now != round:
                # A new start: the starter set `round` before it.
                round = now
                thread = Int64(0)
                step = 0
                signal_word = UInt64(0)
                mutex_word = UInt64(0)
            var pid = Int64(notif[1] & UInt64(0xFFFFFFFF))
            var nr = Int(notif[2] & UInt64(0xFFFFFFFF))
            var word = notif[4]
            var futex = nr == _SYS_FUTEX
            var op = Int(notif[5])
            var from_starter = pid == starter
            if (
                not from_starter
                and thread == Int64(0)
                and nr == _SYS_PRCTL
                and Int(word) == _PR_SET_NAME
            ):
                thread = pid
            var from_thread = thread != Int64(0) and pid == thread
            var starter_waits = from_starter and futex and _is_wait(op)
            var thread_wakes = from_thread and futex and _is_wake(op)
            if step == 0 and starter_waits and signal_word == UInt64(0):
                # The starter waits for the signal before the thread named
                # itself: the name may go on at once when it comes.
                signal_word = word
            elif step == 0 and from_thread and nr == _SYS_PRCTL:
                if signal_word != UInt64(0):
                    step = _STEP_NAMED
                else:
                    held_id = id
                    step = _STEP_NAME_HELD
                    self.shared[].step.store(Int32(step))
                    continue
            elif step == _STEP_NAME_HELD and starter_waits:
                signal_word = word
                replies.go_on(id)
                replies.go_on(held_id)
                step = _STEP_NAMED
                self.shared[].step.store(Int32(step))
                continue
            elif step == _STEP_NAMED and thread_wakes and word == signal_word:
                held_id = id
                held_val = _futex_as(notif)
                step = _STEP_SIGNAL_HELD
                self.shared[].step.store(Int32(step))
                continue
            elif (
                step == _STEP_SIGNAL_HELD
                and starter_waits
                and word != signal_word
            ):
                mutex_word = word
                replies.go_on(id)
                replies.answer(held_id, held_val)
                step = _STEP_SIGNALLED
                self.shared[].step.store(Int32(step))
                continue
            elif (
                step == _STEP_SIGNALLED
                and thread_wakes
                and word == mutex_word
            ):
                held_id = id
                held_val = _futex_as(notif)
                step = _STEP_UNLOCK_HELD
                self.shared[].step.store(Int32(step))
                continue
            elif (
                step == _STEP_UNLOCK_HELD
                and from_starter
                and self.shared[].filled.load() == Int32(1)
            ):
                replies.answer(held_id, held_val)
                step = _STEP_DONE
            self.shared[].step.store(Int32(step))
            replies.go_on(id)


def _futex_as(notif: List[UInt64]) -> Int64:
    """Makes the held thread's futex call as it asked, from this thread
    (the two share an address space, so a private futex is the same one),
    and returns what the call answered: its result or minus its errno."""
    # SAFETY: the six arguments are the held call's registers, passed back
    # by value; the address in the first is the futex word of the held
    # thread's own call, which stays allocated while that thread is held.
    var r = _syscall(
        Int64(_SYS_FUTEX),
        Int64(notif[4]),
        Int64(notif[5]),
        Int64(notif[6]),
        Int64(notif[7]),
        Int64(notif[8]),
        Int64(notif[9]),
    )
    if r < Int64(0):
        return -Int64(Int(get_errno().value))
    return r


struct _Replies(Movable):
    """The supervisor's answers to held calls, through one reply buffer
    made before the filter exists (the supervisor must not allocate once
    it does; see `_Refusal`)."""

    var fd: Int64
    # struct seccomp_notif_resp: id; val; error, flags.
    var resp: List[UInt64]
    var refusal: _Refusal

    def __init__(out self, var refusal: _Refusal):
        self.fd = Int64(-1)
        self.resp = List[UInt64](length=3, fill=UInt64(0))
        self.refusal = refusal^

    def _send(mut self):
        # SAFETY: `resp` is 24 bytes, the size the request encodes, owned by
        # `self`; the kernel reads it and keeps no pointer.
        var rc = _ioctl(self.fd, _IOCTL_NOTIF_SEND, Int(self.resp.unsafe_ptr()))
        if rc != Int32(0):
            var err = Int(get_errno().value)
            if err != 2:  # ENOENT: the caller was interrupted; it asks again
                self.refusal.fail(err)

    def go_on(mut self, id: UInt64):
        """Lets the call `id` go on as it was made."""
        self.resp[0] = id
        self.resp[1] = UInt64(0)
        self.resp[2] = _SECCOMP_USER_NOTIF_FLAG_CONTINUE << 32
        self._send()

    def answer(mut self, id: UInt64, val: Int64):
        """Ends the call `id` with the answer `val` (a result, or minus an
        errno), without making it."""
        self.resp[0] = id
        self.resp[1] = UInt64(0)
        self.resp[2] = UInt64(0)
        if val < Int64(0):
            self.resp[2] = UInt64(Int(val) & 0xFFFFFFFF)  # a negative errno
        else:
            self.resp[1] = UInt64(Int(val))
        self._send()


def _bpf(code: UInt64, jt: Int, jf: Int, k: UInt64) -> UInt64:
    """One `struct sock_filter`: u16 code, u8 jt, u8 jf, u32 k."""
    return code | (UInt64(jt) << 16) | (UInt64(jf) << 24) | (k << 32)


def _install_filter() raises -> Int64:
    """Sends every futex and prctl call of this thread, and of the threads
    it starts from now on, to a new listener, and returns the listener's
    fd. Raises, naming the call and its errno, when the system refuses."""
    if external_call["prctl", Int32](
        Int32(_PR_SET_NO_NEW_PRIVS), Int64(1), Int64(0), Int64(0), Int64(0)
    ) != Int32(0):
        raise Error(
            "prctl(PR_SET_NO_NEW_PRIVS): errno "
            + String(Int(get_errno().value))
        )
    var prog = List[UInt64]()
    prog.append(_bpf(_BPF_LD_W_ABS, 0, 0, 4))  # arch
    prog.append(_bpf(_BPF_JEQ_K, 1, 0, _AUDIT_ARCH))
    prog.append(_bpf(_BPF_RET_K, 0, 0, _SECCOMP_RET_ALLOW))
    prog.append(_bpf(_BPF_LD_W_ABS, 0, 0, 0))  # nr
    prog.append(_bpf(_BPF_JEQ_K, 2, 0, UInt64(_SYS_FUTEX)))
    prog.append(_bpf(_BPF_JEQ_K, 1, 0, UInt64(_SYS_PRCTL)))
    prog.append(_bpf(_BPF_RET_K, 0, 0, _SECCOMP_RET_ALLOW))
    prog.append(_bpf(_BPF_RET_K, 0, 0, _SECCOMP_RET_USER_NOTIF))
    # struct sock_fprog: u16 len (padded to 8), the filter's address.
    var fprog = List[UInt64](length=2, fill=UInt64(0))
    fprog[0] = UInt64(len(prog))
    # SAFETY: `fprog` and the filter `prog` it points at are locals kept
    # alive past the call below (`_ = ...^`); the kernel copies the program
    # before it returns and keeps no pointer to either.
    fprog[1] = UInt64(Int(prog.unsafe_ptr()))
    var fd = _syscall(
        Int64(_SYS_SECCOMP),
        Int64(_SECCOMP_SET_MODE_FILTER),
        Int64(_SECCOMP_FILTER_FLAG_NEW_LISTENER),
        Int64(Int(fprog.unsafe_ptr())),
        Int64(0),
        Int64(0),
        Int64(0),
    )
    if fd < Int64(0):
        var err = Int(get_errno().value)
        _ = fprog^
        _ = prog^
        raise Error(
            "seccomp(SECCOMP_SET_MODE_FILTER, NEW_LISTENER): errno "
            + String(err)
            + " on kernel "
            + _kernel_release()
        )
    _ = fprog^
    _ = prog^
    return fd


struct _Once(ThreadBody):
    """Counts its runs and keeps the name of the thread it ran on."""

    var runs: Int
    var seen_name: String

    def __init__(out self):
        self.runs = 0
        self.seen_name = String()

    def run(mut self) raises:
        self.runs += 1
        self.seen_name = current_thread_name()


@no_inline
def _start(name: String) raises -> NamedThread[_Once]:
    """Starts the thread; its own frame, and that of the start, end here."""
    return NamedThread[_Once](name, _Once())


@no_inline
def _fill_then_join(
    mut thread: NamedThread[_Once], shared: ArcPointer[_Shared]
) raises -> Tuple[Int, Int, String]:
    """Called at the depth `_start` was: fills a block of its frame, which
    covers the stack the start used, with `_FILL_WORD`, says so, joins the
    thread, and returns how many words of the block changed, and the runs
    and name the body saw."""
    var block = stack_allocation[_WORDS, UInt64]()
    # SAFETY: `block` is `_WORDS` words of this frame, which outlives every
    # access below; `memset` writes exactly that many bytes and keeps no
    # pointer. The call also makes the block's address escape, so the reads
    # after `join` load what memory holds.
    _ = external_call["memset", NoneType](block, _FILL_BYTE, _WORDS * 8)
    shared[].filled.store(Int32(1))
    var body = thread.join()
    var changed = 0
    for i in range(_WORDS):
        if block[unsafe_offset=i] != _FILL_WORD:
            changed += 1
    return (changed, body.runs, body.seen_name.copy())


def test_a_started_thread_writes_nothing_to_the_stack_of_its_start() raises:
    var shared = ArcPointer(_Shared())
    shared[].starter_tid.store(Int64(external_call["gettid", Int32]()))
    # Started before the filter, so the supervisor's own calls are not sent
    # to it; its handle goes at once: it serves the rest of the program.
    _ = NamedThread[_Supervisor]("start-order-sv", _Supervisor(shared))
    for _ in range(_SPIN_LIMIT):
        if shared[].ready.load() == Int32(1):
            break
        _yield()
    assert_equal(shared[].ready.load(), Int32(1), "the supervisor to be ready")
    var fd = _install_filter()
    shared[].listener.store(fd)
    var changed = 0
    var ordered = 0
    var ran_as_named = 0
    for r in range(_ROUNDS):
        shared[].filled.store(Int32(0))
        shared[].round.store(Int32(r + 1))
        var thread = _start("start-order")
        var seen = _fill_then_join(thread, shared)
        changed += seen[0]
        if Int(shared[].step.load()) == _STEP_DONE:
            ordered += 1
        if seen[1] == 1 and seen[2] == "start-order":
            ran_as_named += 1
    assert_equal(ordered, _ROUNDS, "starts the supervisor saw in full order")
    assert_equal(changed, 0, "words of the starts' stack the threads wrote")
    assert_equal(ran_as_named, _ROUNDS)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
