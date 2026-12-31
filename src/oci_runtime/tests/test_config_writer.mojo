# =============================================================================
# oci_runtime/tests/test_config_writer.mojo — the rules `config_json`
# writes by, each on a small spec.
# =============================================================================
#
# Holds, as `serde_json`'s pretty form of an `oci-spec` value writes it:
# that a field left `None` is left out and an empty list or map that is
# given is written (`[]`, `{}`), down to a whole minimal file; that the keys
# of every object, the maps' among them, are in byte order (capitals before
# small letters); that a map key set twice keeps its last value; that each
# capability set is written in name order, each capability once, whatever
# the order and repeats given; that strings are escaped as `serde_json`
# escapes them; that the extremes of each number type are written exactly;
# and the shapes of a syscall entry (no `errnoRet` when none, `args` with
# and without `valueTwo`, an empty `args` given), a device rule that
# matches every device, and a device node without mode or owner.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from oci_runtime import (
    Capabilities,
    Capability,
    Device,
    DeviceKind,
    DeviceRule,
    IdMapping,
    Linux,
    Mount,
    NamespaceKind,
    Process,
    Resources,
    Rlimit,
    RlimitKind,
    Root,
    Seccomp,
    SeccompAction,
    SeccompArch,
    SeccompArg,
    SeccompOperator,
    Spec,
    StringMap,
    Syscall,
    User,
    config_json,
)


def _caps(var bounding: List[Capability]) -> Capabilities:
    return Capabilities(
        bounding^,
        List[Capability](),
        List[Capability](),
        List[Capability](),
        List[Capability](),
    )


def _process(var caps: Capabilities, var rlimits: List[Rlimit]) -> Process:
    return Process(
        user=User(0, 0),
        args=List[String](),
        env=List[String](),
        cwd="/",
        capabilities=caps^,
        rlimits=rlimits^,
        no_new_privileges=False,
    )


def _linux(var resources: Optional[Resources] = None) -> Linux:
    return Linux(
        namespaces=List[NamespaceKind](),
        cgroups_path="/c",
        masked_paths=List[String](),
        readonly_paths=List[String](),
        resources=resources^,
    )


def _spec(var process: Process, var linux: Linux) -> Spec:
    return Spec(
        oci_version="1.0.0",
        root=Root("/r", False),
        process=process^,
        mounts=List[Mount](),
        linux=linux^,
    )


def _minimal() -> Spec:
    return _spec(_process(_caps(List[Capability]()), List[Rlimit]()), _linux())


def _between(text: String, start: String, end: String) raises -> String:
    """The part of `text` from the first `start` to the first `end` after
    it, both included."""
    var at = text.find(start).or_else(-1)
    assert_true(at >= 0, String("no ", start, " in:\n", text))
    var stop = text.find(end, at + start.byte_length()).or_else(-1)
    assert_true(stop >= 0, String("no ", end, " after ", start, " in:\n", text))
    return String(text[byte=at : stop + end.byte_length()])


def test_a_minimal_spec_writes_only_what_it_holds() raises:
    """Every `Optional` left `None` is absent (no annotations, hostname,
    mappings, resources, devices, seccomp, `oomScoreAdj`); every list given
    empty is `[]`; the keys are in byte order; the file ends in a newline."""
    var expected = String(
        "{\n",
        '  "linux": {\n',
        '    "cgroupsPath": "/c",\n',
        '    "maskedPaths": [],\n',
        '    "namespaces": [],\n',
        '    "readonlyPaths": []\n',
        "  },\n",
        '  "mounts": [],\n',
        '  "ociVersion": "1.0.0",\n',
        '  "process": {\n',
        '    "args": [],\n',
        '    "capabilities": {\n',
        '      "ambient": [],\n',
        '      "bounding": [],\n',
        '      "effective": [],\n',
        '      "inheritable": [],\n',
        '      "permitted": []\n',
        "    },\n",
        '    "cwd": "/",\n',
        '    "env": [],\n',
        '    "noNewPrivileges": false,\n',
        '    "rlimits": [],\n',
        '    "terminal": false,\n',
        '    "user": {\n',
        '      "gid": 0,\n',
        '      "uid": 0\n',
        "    }\n",
        "  },\n",
        '  "root": {\n',
        '    "path": "/r",\n',
        '    "readonly": false\n',
        "  }\n",
        "}\n",
    )
    assert_equal(config_json(_minimal()), expected)


def test_an_empty_map_and_empty_resources_are_written_as_empty_objects() raises:
    var spec = _spec(
        _process(_caps(List[Capability]()), List[Rlimit]()),
        _linux(Resources()),
    )
    spec.annotations = StringMap()
    var text = config_json(spec)
    assert_true(text.startswith('{\n  "annotations": {},\n'), text)
    assert_true(text.find('    "resources": {}\n').or_else(-1) >= 0, text)
    # An empty `unified` map is an empty object inside its section.
    var files = StringMap()
    var only = _spec(
        _process(_caps(List[Capability]()), List[Rlimit]()),
        _linux(Resources(unified=files^)),
    )
    assert_true(
        config_json(only).find('    "resources": {\n      "unified": {}\n    }').or_else(-1) >= 0
    )


def test_map_keys_are_in_byte_order_and_a_key_set_again_replaces() raises:
    var map = StringMap()
    map.set("b", "2")
    map.set("a.b", "3")
    map.set("a", "1")
    map.set("B", "4")
    map.set("b", "two")
    assert_equal(len(map), 4)
    assert_equal(map.key_at(0), "B")
    assert_equal(map.key_at(1), "a")
    assert_equal(map.key_at(2), "a.b")
    assert_equal(map.key_at(3), "b")
    assert_equal(map.value_at(3), "two")
    assert_equal(map.get("a.b").value(), "3")
    assert_false(Bool(map.get("c")))
    var spec = _minimal()
    spec.annotations = map^
    var text = config_json(spec)
    assert_equal(
        _between(text, '"annotations"', "}"),
        String(
            '"annotations": {\n',
            '    "B": "4",\n',
            '    "a": "1",\n',
            '    "a.b": "3",\n',
            '    "b": "two"\n',
            "  }",
        ),
    )


def test_a_capability_set_is_written_in_name_order_each_once() raises:
    var given: List[Capability] = [
        Capability.SYS_ADMIN,
        Capability.KILL,
        Capability.SYSLOG,
        Capability.CHOWN,
        Capability.KILL,
        Capability.AUDIT_WRITE,
    ]
    var spec = _spec(_process(_caps(given^), List[Rlimit]()), _linux())
    var text = config_json(spec)
    assert_equal(
        _between(text, '"bounding"', "]"),
        String(
            '"bounding": [\n',
            '        "CAP_AUDIT_WRITE",\n',
            '        "CAP_CHOWN",\n',
            '        "CAP_KILL",\n',
            '        "CAP_SYSLOG",\n',
            '        "CAP_SYS_ADMIN"\n',
            "      ]",
        ),
    )
    # The other four sets were given empty and stay so.
    assert_true(text.find('      "ambient": [],\n').or_else(-1) >= 0, text)
    assert_true(text.find('      "permitted": []\n').or_else(-1) >= 0, text)


def test_strings_are_escaped_as_serde_json_escapes_them() raises:
    var spec = _minimal()
    spec.process.cwd = String('q"b\\n\nt\t', chr(1), "é/x")
    var text = config_json(spec)
    assert_true(
        text.find('    "cwd": "q\\"b\\\\n\\nt\\t\\u0001é/x",\n').or_else(-1) >= 0, text
    )


def test_the_extremes_of_each_number_are_written_exactly() raises:
    var limits = List[Rlimit]()
    limits.append(Rlimit(RlimitKind.NOFILE, UInt64.MAX, 0))
    var spec = _spec(
        _process(_caps(List[Capability]()), limits^),
        _linux(Resources(pids_limit=Optional[Int64](Int64.MIN))),
    )
    spec.process.oom_score_adj = Optional[Int32](-1000)
    spec.process.user = User(UInt32.MAX, 0)
    var maps = List[IdMapping]()
    maps.append(IdMapping(0, UInt32.MAX, 1))
    spec.linux.uid_mappings = maps^
    var text = config_json(spec)
    assert_true(text.find('"hard": 18446744073709551615,\n').or_else(-1) >= 0, text)
    assert_true(text.find('"soft": 0,\n').or_else(-1) >= 0, text)
    assert_true(text.find('"limit": -9223372036854775808\n').or_else(-1) >= 0, text)
    assert_true(text.find('    "oomScoreAdj": -1000,\n').or_else(-1) >= 0, text)
    assert_true(text.find('"uid": 4294967295\n').or_else(-1) >= 0, text)
    assert_true(text.find('"hostID": 4294967295,\n').or_else(-1) >= 0, text)
    assert_true(text.find('"type": "RLIMIT_NOFILE"\n').or_else(-1) >= 0, text)
    # Only the uid mapping was given.
    assert_equal(text.find("gidMappings").or_else(-1), -1)


def test_the_shapes_of_seccomp_entries() raises:
    var masked = List[SeccompArg]()
    masked.append(
        SeccompArg(
            index=0,
            value=0x20008,
            op=SeccompOperator.MASKED_EQ,
            value_two=Optional[UInt64](0xFFFFFFFF),
        )
    )
    masked.append(SeccompArg(index=1, value=7, op=SeccompOperator.NE))
    var calls = List[Syscall]()
    calls.append(
        Syscall(
            names=["personality"],
            action=SeccompAction.ALLOW,
            args=Optional[List[SeccompArg]](masked^),
        )
    )
    calls.append(
        Syscall(
            names=["chroot", "setns"],
            action=SeccompAction.ERRNO,
            errno_ret=Optional[UInt32](1),
        )
    )
    calls.append(
        Syscall(
            names=["read"],
            action=SeccompAction.LOG,
            args=Optional[List[SeccompArg]](List[SeccompArg]()),
        )
    )
    var arches: List[SeccompArch] = [SeccompArch.AARCH64, SeccompArch.ARM]
    var linux = _linux()
    linux.seccomp = Seccomp(
        default_action=SeccompAction.KILL_PROCESS,
        architectures=arches^,
        syscalls=calls^,
    )
    var text = config_json(_spec(_process(_caps(List[Capability]()), List[Rlimit]()), linux^))
    assert_equal(
        _between(text, '"seccomp"', "\n    }"),
        String(
            '"seccomp": {\n',
            '      "architectures": [\n',
            '        "SCMP_ARCH_AARCH64",\n',
            '        "SCMP_ARCH_ARM"\n',
            "      ],\n",
            '      "defaultAction": "SCMP_ACT_KILL_PROCESS",\n',
            '      "syscalls": [\n',
            "        {\n",
            '          "action": "SCMP_ACT_ALLOW",\n',
            '          "args": [\n',
            "            {\n",
            '              "index": 0,\n',
            '              "op": "SCMP_CMP_MASKED_EQ",\n',
            '              "value": 131080,\n',
            '              "valueTwo": 4294967295\n',
            "            },\n",
            "            {\n",
            '              "index": 1,\n',
            '              "op": "SCMP_CMP_NE",\n',
            '              "value": 7\n',
            "            }\n",
            "          ],\n",
            '          "names": [\n',
            '            "personality"\n',
            "          ]\n",
            "        },\n",
            "        {\n",
            '          "action": "SCMP_ACT_ERRNO",\n',
            '          "errnoRet": 1,\n',
            '          "names": [\n',
            '            "chroot",\n',
            '            "setns"\n',
            "          ]\n",
            "        },\n",
            "        {\n",
            '          "action": "SCMP_ACT_LOG",\n',
            '          "args": [],\n',
            '          "names": [\n',
            '            "read"\n',
            "          ]\n",
            "        }\n",
            "      ]\n",
            "    }",
        ),
    )


def test_a_rule_for_every_device_and_a_node_without_mode_or_owner() raises:
    var rules = List[DeviceRule]()
    rules.append(DeviceRule(allow=False, access="rwm"))
    rules.append(
        DeviceRule(
            allow=True,
            access="m",
            kind=Optional[DeviceKind](DeviceKind.BLOCK),
        )
    )
    var nodes = List[Device]()
    nodes.append(
        Device(path="/dev/null", kind=DeviceKind.CHAR, major=1, minor=3)
    )
    var linux = _linux(Resources(devices=Optional[List[DeviceRule]](rules^)))
    linux.devices = nodes^
    var text = config_json(
        _spec(_process(_caps(List[Capability]()), List[Rlimit]()), linux^)
    )
    assert_equal(
        _between(text, '"devices": [', "\n    ],"),
        String(
            '"devices": [\n',
            "      {\n",
            '        "major": 1,\n',
            '        "minor": 3,\n',
            '        "path": "/dev/null",\n',
            '        "type": "c"\n',
            "      }\n",
            "    ],",
        ),
    )
    assert_equal(
        _between(text, '"resources"', "\n    }"),
        String(
            '"resources": {\n',
            '      "devices": [\n',
            "        {\n",
            '          "access": "rwm",\n',
            '          "allow": false\n',
            "        },\n",
            "        {\n",
            '          "access": "m",\n',
            '          "allow": true,\n',
            '          "type": "b"\n',
            "        }\n",
            "      ]\n",
            "    }",
        ),
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
