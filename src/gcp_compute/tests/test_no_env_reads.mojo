# The generated modules read no environment, and hold only the methods the
# BUCK file's `methods` names. The generated package is staged whole as
# this test's data, at gen/, and the test reads every file it finds there:
# no list of the generated files is kept here to fall behind what the
# generator writes.
#
# No environment: no file names a way to read it or the FFI a read would go
# through. Configuration is a parameter (the HTTP client, the token source,
# the host); credentials come from the GcpTokenSource a caller passes.
#
# Scope: the methods of BUCK `_METHODS`, on one client per service. BUCK
# passes their counts as defines (`GCP_COMPUTE_*`), so the generated client
# is checked against the list itself: every method, the methods of each
# verb, and the clients. Every other method of the Compute Engine API is
# absent: no per-zone list (Instances, MachineTypes or AcceleratorTypes
# List), no aggregated list of another resource, no start, stop, reset,
# setLabels/setMetadata/setMachineType/setTags or instance-group method, and
# not RegionNetworkEndpointGroups.InsertBeta, which is not a v1 method. The
# operation is compute's own (`status`), never google.longrunning's
# (`done`).
from std.os import listdir
from std.sys.defines import get_defined_int
from std.testing import assert_equal, assert_true


comptime _DIR = "gen/"

# The counts BUCK derives from `_METHODS`.
comptime _METHODS = get_defined_int["GCP_COMPUTE_METHODS"]()
comptime _AGGREGATED_LIST = get_defined_int["GCP_COMPUTE_AGGREGATEDLIST"]()
comptime _DELETE = get_defined_int["GCP_COMPUTE_DELETE"]()
comptime _GET = get_defined_int["GCP_COMPUTE_GET"]()
comptime _INSERT = get_defined_int["GCP_COMPUTE_INSERT"]()
comptime _INVALIDATE_CACHE = get_defined_int["GCP_COMPUTE_INVALIDATECACHE"]()
comptime _LIST = get_defined_int["GCP_COMPUTE_LIST"]()
comptime _PATCH = get_defined_int["GCP_COMPUTE_PATCH"]()
comptime _WAIT = get_defined_int["GCP_COMPUTE_WAIT"]()
comptime _CLIENTS = get_defined_int["GCP_COMPUTE_CLIENTS"]()


def _gen_files() raises -> List[String]:
    """Every file staged under gen/, the parts of a module the generator split
    (the files of gen/_parts/) as `_parts/<file>`."""
    var names = List[String]()
    for entry in listdir(String(_DIR)):
        if entry == "_parts":
            for part in listdir(String(_DIR) + "_parts"):
                names.append("_parts/" + part)
        else:
            names.append(entry)
    return names^


def _files() raises -> List[String]:
    """Every file staged under gen/. Refuses an empty staging, which would
    make each scan below pass over nothing."""
    var names = _gen_files()
    var has_client = False
    for i in range(len(names)):
        if names[i] == "compute.mojo":
            has_client = True
    assert_true(len(names) > 0, "nothing is staged under gen/")
    assert_true(has_client, "gen/ is not the generated package")
    return names^


def _count(hay: String, needle: String) -> Int:
    var n = 0
    var at = hay.find(needle).or_else(-1)
    while at >= 0:
        n += 1
        at = hay.find(needle, at + needle.byte_length()).or_else(-1)
    return n


def _read(name: String) raises -> String:
    with open(String(_DIR) + name, "r") as f:
        return f.read()


def _is_part_of(file: String, stem: String) -> Bool:
    """Whether `file` is `<stem>_pNN.mojo`: a part of module `stem`."""
    var head = stem + "_p"
    if not file.startswith(head) or not file.endswith(".mojo"):
        return False
    var digits = String(file[byte=head.byte_length():file.byte_length() - 5])
    if digits.byte_length() == 0:
        return False
    var b = digits.as_bytes()
    for i in range(len(b)):
        if Int(b[i]) < 48 or Int(b[i]) > 57:
            return False
    return True


def _module(name: String) raises -> String:
    """The text of generated module `name`: its file and, when the generator
    split it (the file is then a facade importing its parts from
    gen/_parts/), each of its parts."""
    var text = _read(name)
    var stem = String(name[byte=0:name.byte_length() - 5])
    for part in listdir(String(_DIR) + "_parts"):
        if _is_part_of(part, stem):
            text += _read("_parts/" + part)
    return text^


def test_no_environment_read() raises:
    var banned: List[String] = [
        "getenv",
        "setenv",
        "_read_env",
        "std.os",
        "EnvSource",
        "libc",
        "external_call",
        "GOOGLE_APPLICATION_CREDENTIALS",
        "CLOUDSDK_",
    ]
    var files = _files()
    for i in range(len(files)):
        var text = _read(files[i])
        for j in range(len(banned)):
            assert_equal(
                _count(text, banned[j]),
                0,
                files[i] + " names " + banned[j] + "; the generated client"
                " takes every input as a parameter",
            )


def test_only_the_called_methods_are_generated() raises:
    var text = _module("compute.mojo")
    # Every generated method, and the methods of each verb: the counts of
    # BUCK `_METHODS`. The verbs add up to every method, so no method of a
    # verb not counted here is generated.
    assert_equal(
        _AGGREGATED_LIST + _DELETE + _GET + _INSERT + _INVALIDATE_CACHE
        + _LIST + _PATCH + _WAIT,
        _METHODS,
    )
    assert_equal(_count(text, "[RT: Runtime](mut self, req: "), _METHODS)
    assert_equal(_count(text, "    def aggregated_list[RT: Runtime]("), _AGGREGATED_LIST)
    assert_equal(_count(text, "    def delete[RT: Runtime]("), _DELETE)
    assert_equal(_count(text, "    def get[RT: Runtime]("), _GET)
    assert_equal(_count(text, "    def insert[RT: Runtime]("), _INSERT)
    assert_equal(_count(text, "    def invalidate_cache[RT: Runtime]("), _INVALIDATE_CACHE)
    assert_equal(_count(text, "    def list[RT: Runtime]("), _LIST)
    assert_equal(_count(text, "    def patch[RT: Runtime]("), _PATCH)
    assert_equal(_count(text, "    def wait[RT: Runtime]("), _WAIT)
    assert_equal(_count(text, "Client[C: Connector, T: GcpTokenSource]"), _CLIENTS)
    # The listings this client serves, each on its service's client.
    var listings: List[String] = [
        '"""GET `/compute/v1/projects/{project}/aggregated/acceleratorTypes`',
        '"""GET `/compute/v1/projects/{project}/aggregated/instances`',
        '"""GET `/compute/v1/projects/{project}/aggregated/machineTypes`',
        '"""GET `/compute/v1/projects/{project}/regions`',
        '"""GET `/compute/v1/projects/{project}/zones`',
    ]
    for i in range(len(listings)):
        assert_equal(_count(text, listings[i]), 1, listings[i])

    var absent: List[String] = [
        "def start",
        "def stop",
        "def reset",
        "def set_labels",
        "def set_metadata",
        "def set_machine_type",
        "def set_tags",
        "def insert_beta",
        "InsertBeta",
        "struct ListInstancesRequest(",
        "struct ListMachineTypesRequest(",
        "struct ListAcceleratorTypesRequest(",
        "AggregatedListDisksRequest",
        "AggregatedListAddressesRequest",
        "AggregatedListSubnetworksRequest",
        "InstanceGroup",
        "GetRegionOperationRequest",
        "GetGlobalOperationRequest",
        "google.longrunning",
    ]
    var files = _files()
    for i in range(len(files)):
        var body = _read(files[i])
        for j in range(len(absent)):
            assert_equal(
                _count(body, absent[j]),
                0,
                files[i] + " names " + absent[j] + "; the client is scoped to"
                " the methods its BUCK file names",
            )


def test_the_operation_is_computes_own() raises:
    var text = _module("compute.mojo")
    var at = text.find("\nstruct Operation(").or_else(-1)
    assert_true(at >= 0, "no Operation struct")
    var end = text.find("\n    def __deinit__", at).or_else(-1)
    var fields = String(text[byte=at:end])
    assert_equal(_count(fields, "    var status: Optional[Operation_Status]\n"), 1)
    assert_equal(_count(fields, "    var error: Optional[Error_]\n"), 1)
    assert_equal(_count(fields, "    var done"), 0)
    assert_equal(_count(fields, "    var response"), 0)
    assert_equal(_count(fields, "    var metadata"), 0)


def test_the_scan_saw_the_client() raises:
    # Not vacuous: the staged module is the generated client.
    var text = _module("compute.mojo")
    assert_equal(
        _count(
            text, "\nstruct InstancesClient[C: Connector, T: GcpTokenSource]"
        ),
        1,
    )
    assert_equal(
        _count(
            text,
            '"""POST `/compute/v1/projects/{project}/zones/{zone}/instances`',
        ),
        1,
    )


def main() raises:
    test_no_environment_read()
    test_only_the_called_methods_are_generated()
    test_the_operation_is_computes_own()
    test_the_scan_saw_the_client()
    print("OK")
