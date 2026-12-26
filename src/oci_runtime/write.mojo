# =============================================================================
# oci_runtime/write.mojo — the bytes of `config.json`.
# =============================================================================
#
# `config_json(spec)` writes a `Spec` as the text jobscheduler's Rust writer
# writes (`render` of `crates/js-contain/src/oci/spec.rs`: `serde_json`'s
# pretty form of the `oci-spec` 0.7 value, every object's keys in byte
# order, each capability set sorted, and a newline): two spaces a level,
# `"key": value`, one member or element a line, `[]` and `{}` for an empty
# list or map. Strings are escaped as `serde_json` escapes them (the `json`
# package's `write_json_string`). The same spec gives the same bytes every
# time.
#
# Each struct writes its keys in byte order by hand; the maps (`StringMap`)
# are kept in that order. A key in camel case keeps the spec's spelling
# (`containerID`, `hostID`, `errnoRet`, `valueTwo`).
# =============================================================================

from json import write_i64_dec, write_json_bool, write_json_string, write_u64_dec

from oci_runtime.kinds import Capability
from oci_runtime.map import StringMap, _before
from oci_runtime.spec import (
    Capabilities,
    Device,
    DeviceRule,
    IdMapping,
    Linux,
    Mount,
    Process,
    Resources,
    Seccomp,
    SeccompArg,
    Spec,
    Syscall,
)


struct _Pretty(Movable):
    """A pretty JSON writer: the bytes so far and, for each object or array
    still open, whether it has no member yet."""

    var out: List[UInt8]
    var _empty: List[Bool]

    def __init__(out self):
        self.out = List[UInt8]()
        self._empty = List[Bool]()

    def _byte(mut self, b: UInt8):
        self.out.append(b)

    def _open(mut self, bracket: UInt8):
        self._byte(bracket)
        self._empty.append(True)

    def _close(mut self, bracket: UInt8):
        var empty = self._empty.pop()
        if not empty:
            self._newline()
        self._byte(bracket)

    def _newline(mut self):
        self._byte(UInt8(ord("\n")))
        for _ in range(len(self._empty)):
            self._byte(UInt8(ord(" ")))
            self._byte(UInt8(ord(" ")))

    def _next(mut self):
        """Starts a member or an element of the innermost open object or
        array: a comma after the one before it, then a new line."""
        if self._empty[len(self._empty) - 1]:
            self._empty[len(self._empty) - 1] = False
        else:
            self._byte(UInt8(ord(",")))
        self._newline()

    def open_object(mut self):
        self._open(UInt8(ord("{")))

    def close_object(mut self):
        self._close(UInt8(ord("}")))

    def open_array(mut self):
        self._open(UInt8(ord("[")))

    def close_array(mut self):
        self._close(UInt8(ord("]")))

    def key(mut self, name: String):
        """Starts the member `name` of the open object; its value is
        written next."""
        self._next()
        write_json_string(self.out, name)
        self._byte(UInt8(ord(":")))
        self._byte(UInt8(ord(" ")))

    def element(mut self):
        """Starts an element of the open array; its value is written next."""
        self._next()

    def string(mut self, text: String):
        write_json_string(self.out, text)

    def unsigned(mut self, value: UInt64):
        write_u64_dec(self.out, value)

    def signed(mut self, value: Int64):
        write_i64_dec(self.out, value)

    def boolean(mut self, value: Bool):
        write_json_bool(self.out, value)


def _strings(mut p: _Pretty, items: List[String]):
    p.open_array()
    for i in range(len(items)):
        p.element()
        p.string(items[i])
    p.close_array()


def _map(mut p: _Pretty, map: StringMap):
    p.open_object()
    for i in range(len(map)):
        p.key(map.key_at(i))
        p.string(map.value_at(i))
    p.close_object()


def _capability_set(mut p: _Pretty, set: List[Capability]):
    """The names of `set` in byte order, each once (`oci-spec` holds a set
    as a hash set, and `render` sorts it)."""
    var names = List[String]()
    for i in range(len(set)):
        var name = set[i].name()
        var at = 0
        while at < len(names) and _before(names[at], name):
            at += 1
        if at == len(names) or names[at] != name:
            names.insert(at, name^)
    _strings(p, names)


def _capabilities(mut p: _Pretty, caps: Capabilities):
    p.open_object()
    p.key("ambient")
    _capability_set(p, caps.ambient)
    p.key("bounding")
    _capability_set(p, caps.bounding)
    p.key("effective")
    _capability_set(p, caps.effective)
    p.key("inheritable")
    _capability_set(p, caps.inheritable)
    p.key("permitted")
    _capability_set(p, caps.permitted)
    p.close_object()


def _process(mut p: _Pretty, process: Process):
    p.open_object()
    p.key("args")
    _strings(p, process.args)
    p.key("capabilities")
    _capabilities(p, process.capabilities)
    p.key("cwd")
    p.string(process.cwd)
    p.key("env")
    _strings(p, process.env)
    p.key("noNewPrivileges")
    p.boolean(process.no_new_privileges)
    if process.oom_score_adj:
        p.key("oomScoreAdj")
        p.signed(Int64(process.oom_score_adj.value()))
    p.key("rlimits")
    p.open_array()
    for i in range(len(process.rlimits)):
        ref limit = process.rlimits[i]
        p.element()
        p.open_object()
        p.key("hard")
        p.unsigned(limit.hard)
        p.key("soft")
        p.unsigned(limit.soft)
        p.key("type")
        p.string(limit.kind.name())
        p.close_object()
    p.close_array()
    p.key("terminal")
    p.boolean(process.terminal)
    p.key("user")
    p.open_object()
    p.key("gid")
    p.unsigned(UInt64(process.user.gid))
    p.key("uid")
    p.unsigned(UInt64(process.user.uid))
    p.close_object()
    p.close_object()


def _mount(mut p: _Pretty, mount: Mount):
    p.open_object()
    p.key("destination")
    p.string(mount.destination)
    p.key("options")
    _strings(p, mount.options)
    p.key("source")
    p.string(mount.source)
    p.key("type")
    p.string(mount.kind)
    p.close_object()


def _id_mappings(mut p: _Pretty, maps: List[IdMapping]):
    p.open_array()
    for i in range(len(maps)):
        p.element()
        p.open_object()
        p.key("containerID")
        p.unsigned(UInt64(maps[i].container_id))
        p.key("hostID")
        p.unsigned(UInt64(maps[i].host_id))
        p.key("size")
        p.unsigned(UInt64(maps[i].size))
        p.close_object()
    p.close_array()


def _device(mut p: _Pretty, device: Device):
    p.open_object()
    if device.file_mode:
        p.key("fileMode")
        p.unsigned(UInt64(device.file_mode.value()))
    if device.gid:
        p.key("gid")
        p.unsigned(UInt64(device.gid.value()))
    p.key("major")
    p.signed(device.major)
    p.key("minor")
    p.signed(device.minor)
    p.key("path")
    p.string(device.path)
    p.key("type")
    p.string(device.kind.name())
    if device.uid:
        p.key("uid")
        p.unsigned(UInt64(device.uid.value()))
    p.close_object()


def _device_rule(mut p: _Pretty, rule: DeviceRule):
    p.open_object()
    p.key("access")
    p.string(rule.access)
    p.key("allow")
    p.boolean(rule.allow)
    if rule.major:
        p.key("major")
        p.signed(rule.major.value())
    if rule.minor:
        p.key("minor")
        p.signed(rule.minor.value())
    if rule.kind:
        p.key("type")
        p.string(rule.kind.value().name())
    p.close_object()


def _resources(mut p: _Pretty, resources: Resources):
    p.open_object()
    if resources.devices:
        p.key("devices")
        p.open_array()
        ref rules = resources.devices.value()
        for i in range(len(rules)):
            p.element()
            _device_rule(p, rules[i])
        p.close_array()
    if resources.pids_limit:
        p.key("pids")
        p.open_object()
        p.key("limit")
        p.signed(resources.pids_limit.value())
        p.close_object()
    if resources.unified:
        p.key("unified")
        _map(p, resources.unified.value())
    p.close_object()


def _seccomp_arg(mut p: _Pretty, arg: SeccompArg):
    p.open_object()
    p.key("index")
    p.unsigned(arg.index)
    p.key("op")
    p.string(arg.op.name())
    p.key("value")
    p.unsigned(arg.value)
    if arg.value_two:
        p.key("valueTwo")
        p.unsigned(arg.value_two.value())
    p.close_object()


def _syscall(mut p: _Pretty, call: Syscall):
    p.open_object()
    p.key("action")
    p.string(call.action.name())
    if call.args:
        p.key("args")
        p.open_array()
        ref args = call.args.value()
        for i in range(len(args)):
            p.element()
            _seccomp_arg(p, args[i])
        p.close_array()
    if call.errno_ret:
        p.key("errnoRet")
        p.unsigned(UInt64(call.errno_ret.value()))
    p.key("names")
    _strings(p, call.names)
    p.close_object()


def _seccomp(mut p: _Pretty, seccomp: Seccomp):
    p.open_object()
    p.key("architectures")
    p.open_array()
    for i in range(len(seccomp.architectures)):
        p.element()
        p.string(seccomp.architectures[i].name())
    p.close_array()
    p.key("defaultAction")
    p.string(seccomp.default_action.name())
    if seccomp.default_errno_ret:
        p.key("defaultErrnoRet")
        p.unsigned(UInt64(seccomp.default_errno_ret.value()))
    p.key("syscalls")
    p.open_array()
    for i in range(len(seccomp.syscalls)):
        p.element()
        _syscall(p, seccomp.syscalls[i])
    p.close_array()
    p.close_object()


def _linux(mut p: _Pretty, linux: Linux):
    p.open_object()
    p.key("cgroupsPath")
    p.string(linux.cgroups_path)
    if linux.devices:
        p.key("devices")
        p.open_array()
        ref devices = linux.devices.value()
        for i in range(len(devices)):
            p.element()
            _device(p, devices[i])
        p.close_array()
    if linux.gid_mappings:
        p.key("gidMappings")
        _id_mappings(p, linux.gid_mappings.value())
    p.key("maskedPaths")
    _strings(p, linux.masked_paths)
    p.key("namespaces")
    p.open_array()
    for i in range(len(linux.namespaces)):
        p.element()
        p.open_object()
        p.key("type")
        p.string(linux.namespaces[i].name())
        p.close_object()
    p.close_array()
    p.key("readonlyPaths")
    _strings(p, linux.readonly_paths)
    if linux.resources:
        p.key("resources")
        _resources(p, linux.resources.value())
    if linux.seccomp:
        p.key("seccomp")
        _seccomp(p, linux.seccomp.value())
    if linux.uid_mappings:
        p.key("uidMappings")
        _id_mappings(p, linux.uid_mappings.value())
    p.close_object()


def config_json(spec: Spec) -> String:
    """The text of `config.json` for `spec`, ending in a newline: the bytes
    jobscheduler's Rust writer writes for the same values."""
    var p = _Pretty()
    p.open_object()
    if spec.annotations:
        p.key("annotations")
        _map(p, spec.annotations.value())
    if spec.hostname:
        p.key("hostname")
        p.string(spec.hostname.value())
    p.key("linux")
    _linux(p, spec.linux)
    p.key("mounts")
    p.open_array()
    for i in range(len(spec.mounts)):
        p.element()
        _mount(p, spec.mounts[i])
    p.close_array()
    p.key("ociVersion")
    p.string(spec.oci_version)
    p.key("process")
    _process(p, spec.process)
    p.key("root")
    p.open_object()
    p.key("path")
    p.string(spec.root.path)
    p.key("readonly")
    p.boolean(spec.root.readonly)
    p.close_object()
    p.close_object()
    p.out.append(UInt8(ord("\n")))
    return String(from_utf8_lossy=p.out)
