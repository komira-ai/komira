"""The CPU-level variant of libkomira that this CPU runs, chosen from a native
directory's `VARIANTS` manifest (docs/design/isa_variants.md, decision 5), as
the Python package's `_select_variant` chooses it.

A native directory with more than one CPU level of libkomira holds the floor
at its plain path (`libkomira.so`), every higher level under
`variants/<level>/`, and the manifest `VARIANTS`, which the build writes from
the platform row: one line per variant, lowest first, of three tab-separated
fields, the variant's name, its file relative to the directory and the
space-separated features it needs in the spelling of Linux's /proc/cpuinfo.
Fields after the third are ignored, so the manifest can grow.

`select_variant` reads the manifest, reads the CPU's features only when a line
lists any (the words of the `flags` line on x86_64, of the `Features` line on
aarch64, that every processor lists: a thread may run on any of them), and
answers the file of the last line whose features the CPU all has. A missing or
malformed manifest, an unreadable cpuinfo and a missing file are
LIBRARY_NOT_LOADED; a CPU that runs no line is CPU_UNSUPPORTED, naming the
floor and the features of it the CPU lacks. A lower variant is never opened in
place of a missing one. The module reads files and holds no foreign pointer.
"""

from std.os.path import exists, isfile
from std.sys import CompilationTarget

from komira_error import CPU_UNSUPPORTED, KomiraError, LIBRARY_NOT_LOADED, Stage

comptime MANIFEST: StaticString = "VARIANTS"
"""The manifest's file name in a native directory."""


@fieldwise_init
struct Variant(Copyable, Movable):
    """One line of a manifest: the variant's name, its file relative to the
    directory, and the CPU features it needs."""

    var name: String
    var path: String
    var features: List[String]


def this_system() -> String:
    """The system this program was built for, spelled as Python's
    `sys.platform` spells it: `linux` or `darwin`."""
    comptime if CompilationTarget.is_macos():
        return "darwin"
    else:
        return "linux"


def this_machine() -> String:
    """The machine this program was built for, spelled as Python's
    `platform.machine()` spells it: `x86_64`, `aarch64` on Linux, `arm64` on
    macOS."""
    comptime if CompilationTarget.is_x86():
        return "x86_64"
    elif CompilationTarget.is_macos():
        return "arm64"
    else:
        return "aarch64"


def feature_key(system: String, machine: String) -> String:
    """The /proc/cpuinfo key whose words are a processor's features: `flags`
    on Linux x86_64, `Features` on Linux aarch64, and none (empty) anywhere
    else, where the features are not read."""
    if system != "linux":
        return ""
    if machine == "x86_64":
        return "flags"
    if machine == "aarch64":
        return "Features"
    return ""


def words(text: String) -> List[String]:
    """The words of `text`, split at spaces, tabs and carriage returns."""
    var spaced = text.replace("\t", " ").replace("\r", " ")
    var parts = spaced.split(" ")
    var out = List[String]()
    for i in range(len(parts)):
        var w = String(parts[i])
        if w != "":
            out.append(w)
    return out^


def _has(have: List[String], word: String) -> Bool:
    for i in range(len(have)):
        if have[i] == word:
            return True
    return False


def cpu_features(cpuinfo: String, key: String) -> List[String]:
    """The features every processor of `cpuinfo` (the text of /proc/cpuinfo)
    lists on its `key` line, in the first such line's order. Other lines,
    `vmx flags` among them, are not read; a feature is a whole word. A text
    with no `key` line has no features."""
    var lines = cpuinfo.split("\n")
    var common = List[String]()
    var seen = False
    for i in range(len(lines)):
        var line = String(lines[i])
        var colon = line.find(":").or_else(-1)
        if colon < 0:
            continue
        var name = words(String(line[byte=:colon]))
        if len(name) != 1 or name[0] != key:
            continue
        var listed = words(String(line[byte = colon + 1 :]))
        if not seen:
            common = listed^
            seen = True
            continue
        var kept = List[String]()
        for f in range(len(common)):
            if _has(listed, common[f]):
                kept.append(common[f])
        common = kept^
    return common^


def _inside(path: String) -> Bool:
    """Whether a manifest's `path` names a file inside its directory: not
    absolute, and no `..` segment."""
    if path.startswith("/"):
        return False
    var segments = path.split("/")
    for i in range(len(segments)):
        if segments[i] == "..":
            return False
    return True


def parse_manifest(manifest: String, text: String) raises KomiraError -> List[Variant]:
    """The lines of the manifest text `text`, read from the file `manifest`,
    as variants in the file's order. A manifest with no line, or with a line
    without a name, a path inside the directory and a features field, is
    LIBRARY_NOT_LOADED naming the file and the line."""
    var lines = text.split("\n")
    var count = len(lines)
    if count > 0 and lines[count - 1] == "":
        count -= 1
    if count == 0:
        raise _not_loaded(String("the variant manifest ") + manifest + " names no variant")
    var variants = List[Variant]()
    for i in range(count):
        var line = String(lines[i])
        var fields = line.split("\t")
        var number = String(i + 1)
        if len(fields) < 3 or fields[0] == "" or fields[1] == "":
            raise _not_loaded(
                String("line ") + number + " of the variant manifest " + manifest
                + " is not `<name><TAB><path><TAB><features>`: " + repr(line)
            )
        var path = String(fields[1])
        if not _inside(path):
            raise _not_loaded(
                String("line ") + number + " of the variant manifest " + manifest + " names " + repr(path)
                + ", which is not a path inside its directory"
            )
        variants.append(Variant(String(fields[0]), path^, words(String(fields[2]))))
    return variants^


def read_manifest(directory: String) raises KomiraError -> List[Variant]:
    """The variants of `<directory>/VARIANTS` (`parse_manifest`). A manifest
    that cannot be read or is not UTF-8 is LIBRARY_NOT_LOADED naming it."""
    var manifest = directory + "/" + MANIFEST
    var data: List[UInt8]
    try:
        with open(manifest, "r") as f:
            data = f.read_bytes()
    except e:
        raise _not_loaded(String("cannot read the variant manifest ") + manifest + ": " + String(e))
    # UTF-8 is the bytes a lossy decode leaves unchanged: any other byte is
    # replaced by U+FFFD, whose encoding differs from what it replaced.
    var text = String(from_utf8_lossy=Span(data))
    var decoded = text.as_bytes()
    var same = len(decoded) == len(data)
    for i in range(min(len(decoded), len(data))):
        if decoded[i] != data[i]:
            same = False
    if not same:
        raise _not_loaded(String("the variant manifest ") + manifest + " is not UTF-8")
    return parse_manifest(manifest, text)


def choose(variants: List[Variant], have: List[String]) -> Optional[Int]:
    """The index of the last variant whose features are all in `have`, or
    none when no variant's are. A manifest is read as written, not sorted."""
    var chosen = Optional[Int](None)
    for i in range(len(variants)):
        var all = True
        for f in range(len(variants[i].features)):
            if not _has(have, variants[i].features[f]):
                all = False
        if all:
            chosen = i
    return chosen


def select_variant(directory: String, cpuinfo_path: String, system: String, machine: String) raises KomiraError -> String:
    """The path of the variant of libkomira in `directory` that this CPU runs
    fastest: `directory` joined with the file of the last manifest line whose
    features the CPU all has (`choose`). `system` and `machine` are the
    platform's (`this_system`, `this_machine`); the features are read from
    `cpuinfo_path` only when a line lists any.

    LIBRARY_NOT_LOADED when the manifest is missing or malformed, when it
    lists features and the platform has no feature key, when `cpuinfo_path`
    cannot be read, and when the chosen file is missing; CPU_UNSUPPORTED,
    naming the floor (the first line) and the features of it the CPU lacks,
    when the CPU runs no line."""
    var manifest = directory + "/" + MANIFEST
    var variants = read_manifest(directory)
    var listed = False
    for i in range(len(variants)):
        if len(variants[i].features) != 0:
            listed = True
    var have = List[String]()
    var key = String("")
    if listed:
        key = feature_key(system, machine)
        if key == "":
            raise _not_loaded(
                String("the variant manifest ") + manifest
                + " lists CPU features, which are read from /proc/cpuinfo only on Linux x86_64 and aarch64, and this is "
                + system + " " + machine
            )
        var data: List[UInt8]
        try:
            with open(cpuinfo_path, "r") as f:
                data = f.read_bytes()
        except e:
            raise _not_loaded(
                String("cannot read the CPU features from ") + cpuinfo_path
                + ", so it is not known which variant of libkomira in " + directory + " this CPU runs: " + String(e)
            )
        # A byte that is not UTF-8 is replaced, as the Python selector reads it:
        # the flags are ASCII words, and the rest of the text is not read.
        have = cpu_features(String(from_utf8_lossy=Span(data)), key)
    var chosen = choose(variants, have)
    if not chosen:
        ref floor = variants[0]
        var missing = List[String]()
        for f in range(len(floor.features)):
            if not _has(have, floor.features[f]):
                missing.append(floor.features[f])
        raise KomiraError(
            Stage.SETUP,
            String("this CPU runs no variant of libkomira in ") + directory + ": the lowest, " + floor.name
            + ", needs " + ", ".join(missing) + ", which the `" + key + "` lines of " + cpuinfo_path
            + " do not all list",
            code=String(CPU_UNSUPPORTED),
        )
    ref picked = variants[chosen.value()]
    var file = directory + "/" + picked.path
    if not isfile(file):
        raise _not_loaded(
            String("the variant manifest ") + manifest + " names " + file + " for " + picked.name
            + ", the variant this CPU runs, and there is no such file; no lower variant is loaded in its place"
        )
    return file


def variant_file(path: String, cpuinfo_path: String) raises KomiraError -> Optional[String]:
    """For a library `path` with a directory (one with a `/`) whose directory
    holds a `VARIANTS` manifest, the variant of that directory this CPU runs
    (`select_variant` on this platform); none for a bare file name, which the
    loader looks up on its search path, and for a directory with no manifest,
    which holds one library. A `VARIANTS` that is there and cannot be read (a
    directory, say) is refused by `read_manifest`, not taken for no manifest."""
    var slash = path.rfind("/").or_else(-1)
    if slash < 0:
        return None
    var directory = String(path[byte=:slash])
    if not exists(directory + "/" + MANIFEST):
        return None
    return select_variant(directory, cpuinfo_path, this_system(), this_machine())


def _not_loaded(var message: String) -> KomiraError:
    return KomiraError(Stage.SETUP, message^, code=String(LIBRARY_NOT_LOADED))
