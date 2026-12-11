// =============================================================================
// static_rt.c -- the Mojo runtime entry points a static Mojo program links.
// =============================================================================
//
// A Mojo program calls a dozen C functions of Modular's runtime library
// libKGENCompilerRTShared by name: the standard library's program start (argv,
// the fault handler, the global table, the async runtime's CPU device), its
// allocator and its error paths. An ordinary `mojo_binary` loads that shared
// library. A static one (`mojo_binary(static = True)`) links this file instead,
// built for musl, so the program is one file with no shared library
// (docs/design/static_mojo_programs.md, section 3).
//
// FFI-BOUNDARY: compiled Mojo calls these by C name: the compiler and the
// standard library, never komira's Mojo code (the pointer lint's
// `runtime_entry` rule refuses an `external_call` of one under src/).
//   - Memory from KGEN_CompilerRT_AlignedAlloc is owned by the caller and freed
//     by KGEN_CompilerRT_AlignedFree, in the same program.
//   - A global's value is owned by the table from the moment its `init`
//     returns it until KGEN_CompilerRT_DestroyGlobals, which passes it to its
//     `destroy` and forgets it. The table owns its copy of each name.
//   - The `argv` strings are the C start code's; they live as long as the
//     process and are never freed. The table of their lengths is this file's,
//     allocated once by KGEN_CompilerRT_SetArgV.
//   - The CPU device handle is a static byte, never allocated or freed.
//
// Which parts are Modular's
// -------------------------
// KGEN_CompilerRT_fprintf, the allocator of KGEN_CompilerRT_AlignedAlloc and
// KGEN_CompilerRT_AlignedFree, and the argv list of KGEN_CompilerRT_SetArgV and
// KGEN_CompilerRT_GetArgV are derived from Modular's published runtime source at
// the tag mojo/v1.1.0 (Mojo/lib/CompilerRT/System.cpp, Memory.cpp and
// Support/lib/AlignedAlloc.cpp), under this notice:
//
//   Copyright (c) 2026, Modular Inc. All rights reserved.
//
//   Licensed under the Apache License v2.0 with LLVM Exceptions:
//   https://llvm.org/LICENSE.txt
//
//   Unless required by applicable law or agreed to in writing, software
//   distributed under the License is distributed on an "AS IS" BASIS,
//   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//   See the License for the specific language governing permissions and
//   limitations under the License.
//
// The license text is LICENSE.modular, beside this file. What was changed
// (section 4(b) of that license): the C++ was rewritten in C; the allocator
// always uses the C library's (Modular's uses tcmalloc unless
// KGEN_CompilerRT_SetAsanAllocators has run) and refuses a size whose rounding
// up to the alignment overflows; the argv list keeps pointers to the C start
// code's strings with their lengths instead of copying them into std::string.
// The rest of the file is komira's, under komira's Apache License (LICENSE at
// the repository root). README.md, beside this file, says how each entry point
// differs from Modular's library.

#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

// A Mojo `StringSlice`, and an `llvm::StringRef`: a pointer and a length,
// passed by value. Two machine words: on x86_64 and arm64 a C struct of a
// pointer and a size_t is passed the same way (two integer registers).
typedef struct {
    const char *data;
    size_t len;
} rt_str;

// -----------------------------------------------------------------------------
// Memory (Mojo/lib/CompilerRT/Memory.cpp, Support/lib/AlignedAlloc.cpp)
// -----------------------------------------------------------------------------

// kPreferredMemoryAlignment (Support/include/Support/AlignedAlloc.h).
#if defined(__x86_64__)
#define RT_PREFERRED_ALIGNMENT 64
#else
#define RT_PREFERRED_ALIGNMENT 16
#endif

// M::alignedAlloc: the C library's malloc up to 8 bytes of alignment, else
// aligned_alloc of the size rounded up to a multiple of the alignment. A size
// whose rounding overflows is refused (null).
static void *rt_aligned_alloc(size_t alignment, size_t size) {
    if (alignment <= 8)
        return malloc(size);
    if (size > SIZE_MAX - (alignment - 1))
        return NULL;
    size = (size + alignment - 1) & ~(alignment - 1);
    return aligned_alloc(alignment, size);
}

// Memory aligned to `alignment`, or to the preferred alignment when it is not
// positive.
void *KGEN_CompilerRT_AlignedAlloc(ssize_t alignment, ssize_t size) {
    if (alignment <= 0)
        alignment = RT_PREFERRED_ALIGNMENT;
    return rt_aligned_alloc((size_t)alignment, (size_t)size);
}

// Frees memory from KGEN_CompilerRT_AlignedAlloc.
void KGEN_CompilerRT_AlignedFree(void *ptr) { free(ptr); }

// -----------------------------------------------------------------------------
// The async runtime's CPU device (Mojo/lib/CompilerRT/AsyncRT.cpp)
// -----------------------------------------------------------------------------
//
// The standard library's program start creates the CPU device as the global
// "Runtime" and releases it when the globals are destroyed. A static program
// runs no work on it: no thread pool is started. A program that schedules work
// (the standard library's tasks) imports KGEN_CompilerRT_AsyncRT_Execute, which
// this file does not define, and is refused before it links.

static char rt_cpu_device;

// The one device: the address of a static byte, never null.
void *KGEN_CompilerRT_AsyncRT_GetOrCreateCPUDevice(void) { return &rt_cpu_device; }

// No thread of the program belongs to a device: null.
void *KGEN_CompilerRT_AsyncRT_GetCurrentCPUDevice(void) { return NULL; }

// The static device holds no reference count: nothing to release.
void KGEN_CompilerRT_AsyncRT_ReleaseCPUDevice(void *device) { (void)device; }

// -----------------------------------------------------------------------------
// Globals (Mojo/lib/CompilerRT/Globals.cpp)
// -----------------------------------------------------------------------------
//
// A table of named globals under one mutex. A name is looked up by its bytes.
// `init` runs at most once per name, under the lock; a null `init` returns
// null; a null result of `init` is not stored. The mutex is recursive, so an
// `init` may look up another global. KGEN_CompilerRT_DestroyGlobals passes each
// value to its `destroy` in the reverse order of creation and empties the table.
//
// The table holds at most RT_MAX_GLOBALS names: fixed at build time, no growth.
// One more is a fault of the program; it is reported and the program aborts.

#define RT_MAX_GLOBALS 4096

typedef struct {
    char *name;
    size_t len;
    void *value;
    void (*destroy)(void *);
} rt_global;

static rt_global rt_globals[RT_MAX_GLOBALS];
static size_t rt_global_count;
static pthread_mutex_t rt_globals_lock;
static pthread_once_t rt_globals_once = PTHREAD_ONCE_INIT;

static void rt_globals_init(void) {
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&rt_globals_lock, &attr);
    pthread_mutexattr_destroy(&attr);
}

static void rt_globals_acquire(void) {
    pthread_once(&rt_globals_once, rt_globals_init);
    pthread_mutex_lock(&rt_globals_lock);
}

static rt_global *rt_globals_find(rt_str name) {
    for (size_t i = 0; i < rt_global_count; ++i) {
        rt_global *g = &rt_globals[i];
        if (g->len == name.len && memcmp(g->name, name.data, name.len) == 0)
            return g;
    }
    return NULL;
}

static void rt_globals_full(rt_str name) {
    fprintf(stderr,
            "mojo_compiler_rt: the global %.*s is one more than the %d named "
            "globals a static program holds\n",
            (int)(name.len > INT_MAX ? INT_MAX : name.len), name.data, RT_MAX_GLOBALS);
    abort();
}

// The value of the global `name`, made by `init` the first time.
void *KGEN_CompilerRT_GetOrCreateGlobal(rt_str name, void *(*init)(void), void (*destroy)(void *)) {
    rt_globals_acquire();
    rt_global *found = rt_globals_find(name);
    if (found != NULL) {
        void *value = found->value;
        pthread_mutex_unlock(&rt_globals_lock);
        return value;
    }
    if (init == NULL) {
        pthread_mutex_unlock(&rt_globals_lock);
        return NULL;
    }
    void *value = init();
    if (value == NULL) {
        pthread_mutex_unlock(&rt_globals_lock);
        return NULL;
    }
    // `init` may have made this very name through a nested lookup.
    found = rt_globals_find(name);
    if (found != NULL) {
        void *kept = found->value;
        pthread_mutex_unlock(&rt_globals_lock);
        if (destroy != NULL)
            destroy(value);
        return kept;
    }
    if (rt_global_count == RT_MAX_GLOBALS)
        rt_globals_full(name);
    char *copy = malloc(name.len + 1);
    if (copy == NULL) {
        fprintf(stderr, "mojo_compiler_rt: out of memory for the name of a global\n");
        abort();
    }
    memcpy(copy, name.data, name.len);
    copy[name.len] = '\0';
    rt_globals[rt_global_count] = (rt_global){copy, name.len, value, destroy};
    ++rt_global_count;
    pthread_mutex_unlock(&rt_globals_lock);
    return value;
}

// Destroys every global, the last made first, and empties the table.
void KGEN_CompilerRT_DestroyGlobals(void) {
    for (;;) {
        rt_globals_acquire();
        if (rt_global_count == 0) {
            pthread_mutex_unlock(&rt_globals_lock);
            return;
        }
        --rt_global_count;
        rt_global g = rt_globals[rt_global_count];
        rt_globals[rt_global_count] = (rt_global){NULL, 0, NULL, NULL};
        pthread_mutex_unlock(&rt_globals_lock);
        // Outside the lock: a `destroy` may look a global up.
        if (g.destroy != NULL)
            g.destroy(g.value);
        free(g.name);
    }
}

// -----------------------------------------------------------------------------
// Arguments (Mojo/lib/CompilerRT/System.cpp)
// -----------------------------------------------------------------------------

// What KGEN_CompilerRT_GetArgV hands Mojo: a pointer to `size` strings.
typedef struct {
    rt_str *args;
    size_t size;
} rt_argv;

// Before KGEN_CompilerRT_SetArgV: one empty argument, as Modular's library.
static rt_str rt_no_args[1] = {{"", 0}};
static rt_argv rt_args = {rt_no_args, 1};

void KGEN_CompilerRT_GetArgV(rt_argv *result) { *result = rt_args; }

// Records the C start code's argv: one allocation of `argc` strings.
void KGEN_CompilerRT_SetArgV(int argc, char **argv) {
    size_t n = argc > 0 ? (size_t)argc : 0;
    rt_str *args = n > 0 ? malloc(n * sizeof(rt_str)) : NULL;
    if (n > 0 && args == NULL) {
        fprintf(stderr, "mojo_compiler_rt: out of memory for argv\n");
        abort();
    }
    for (size_t i = 0; i < n; ++i)
        args[i] = (rt_str){argv[i], strlen(argv[i])};
    if (rt_args.args != rt_no_args)
        free(rt_args.args);
    rt_args = (rt_argv){n > 0 ? args : rt_no_args, n};
}

// -----------------------------------------------------------------------------
// Stack traces and printing (Mojo/lib/CompilerRT/System.cpp)
// -----------------------------------------------------------------------------

// No stack trace: 0 bytes. Modular's library also returns 0 unless its
// configuration (`MODULAR_DEBUG`, `modular.cfg`) asks for traces, which a
// static program does not read.
int KGEN_CompilerRT_GetStackTrace(char **strings, unsigned depth) {
    (void)strings;
    (void)depth;
    return 0;
}

// No fault handler: a fault ends the program by the signal's default action.
void KGEN_CompilerRT_PrintStackTraceOnFault(void) {}

int KGEN_CompilerRT_fprintf(FILE *stream, const char *format, ...) {
    va_list args;
    va_start(args, format);
    int result = vfprintf(stream, format, args);
    va_end(args);
    return result;
}
