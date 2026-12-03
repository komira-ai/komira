# =============================================================================
# test_shadowed_local_not_a_reference.mojo -- a binding named like a
#   declaration elsewhere is no reference to it: a name refers to what the
#   innermost scope holding it declares.
# =============================================================================
#
#   parameters  `limit`, a parameter of `check`, is named like
#               `Config.limit`; its uses in `check` are no references, and
#               `limit` inside Config's method is Config's.
#   locals      a local `const` and `var` named like a method and a field
#               (`over`, `count`) are no references, and neither are both
#               names of a destructuring `const a, var b = ...`.
#   payloads    a `for`, `if`, `while`, `catch`, `else`, `errdefer` and `=>`
#               payload (`|count|`, `|*v|`, `|e|`, ...) is no reference, and
#               a member of one is a value, not the field of the same name.
#               A payload with no block ends with its statement: at its `;`,
#               at the `}` of a `switch` that ends it, or at the `)` around
#               it, so a local after it is still a local and its name is no
#               binding past the `)`.
#   asm         an `asm` operand's `[name]` is no reference.
#   labels      `blk:` and `break :blk`, `outer:` and `continue :outer` name
#               no definition.
#   containers  a container declared in a block is a definition: its name
#               and its members resolve; another function's local of the
#               same name does not reach it.
#   members     `self.count` resolves to the field through `self: Config`,
#               and the field's name and the method's are no uses.
# =============================================================================

from std.testing import TestSuite, assert_equal

from scip_zig import ZigFileIndex, ZigSource, zig_index_files, zig_unresolved_name

comptime _SRC: String = (
    "const Config = struct {\n"
    "    const limit = 8;\n"
    "    count: u8,\n"
    "    fn over(self: Config) bool {\n"
    "        return self.count > limit;\n"
    "    }\n"
    "};\n"
    "fn check(limit: u8, items: []const Config) bool {\n"
    "    for (items) |count| {\n"
    "        if (count.count > limit) return true;\n"
    "    }\n"
    "    const over = limit + 1;\n"
    "    var count: u8 = over;\n"
    "    count += 1;\n"
    "    blk: {\n"
    "        break :blk;\n"
    "    }\n"
    "    outer: while (count < 9) : (count += 1) {\n"
    "        continue :outer;\n"
    "    }\n"
    "    const Local = struct {\n"
    "        const k = 1;\n"
    "    };\n"
    "    _ = Local.k;\n"
    "    return Config.over(items[0]) and count > 0;\n"
    "}\n"
    "fn other(maybe: ?u8, all: []u8) u8 {\n"
    "    const Local = 2;\n"
    "    if (maybe) |v| return v + Local;\n"
    "    for (all) |*v| v.* += 1;\n"
    "    const r = fallible() catch |e| return e.code;\n"
    "    _ = r;\n"
    "    if (maybe) |v| {} else |e| _ = e.code;\n"
    "    switch (all[0]) {\n"
    "        else => |v| _ = v.bits,\n"
    "    }\n"
    "    return 0;\n"
    "}\n"
    "fn fallible() !u8 {\n"
    "    return 1;\n"
    "}\n"
    "fn more(xs: []const u8, o: ?u8) !u8 {\n"
    "    errdefer |err| log(err);\n"
    "    for (xs) |x| switch (x) {\n"
    "        else => {},\n"
    "    }\n"
    "    const y = 1;\n"
    "    const a, var b = .{ y, 2 };\n"
    "    b += a;\n"
    "    const z = (if (o) |w| w else 0) + w;\n"
    "    asm volatile (\"nop\" : [ret] \"=r\" (-> usize));\n"
    "    while (o) |v| : (b += 1) {\n"
    "        _ = v;\n"
    "    }\n"
    "    return z + xs.len;\n"
    "}\n"
    "fn log(e: anyerror) void {\n"
    "    _ = e;\n"
    "}\n"
)


def _refs(x: ZigFileIndex) -> String:
    var out = String()
    for i in range(len(x.references)):
        ref r = x.references[i]
        var line = String(r.range[0] + 1)
        if r.unresolved == 0:
            out += line + " " + r.name + " " + r.symbol.replace("scip-zig . . . `s.zig`/", "") + "\n"
        else:
            out += line + " " + r.name + " ? " + zig_unresolved_name(r.unresolved) + "\n"
    return out^


def test_bindings_are_no_references() raises:
    var sources = List[ZigSource]()
    sources.append(ZigSource("s.zig", _SRC))
    var x = zig_index_files(sources)
    assert_equal(
        _refs(x[0]),
        # Config's method: its own `limit` and its field through `self`.
        "4 Config Config#\n"
        + "5 count Config#count.\n"
        + "5 limit Config#limit.\n"
        # check: the parameter `limit`, the payload `count`, the locals
        # `over` and `count` and the labels are no references.
        + "8 Config Config#\n"
        + "10 count ? value\n"
        + "24 Local check().Local#\n"
        + "24 k check().Local#k.\n"
        + "25 Config Config#\n"
        + "25 over Config#over().\n"
        # other: its own `Local` is a local; payloads are values.
        + "31 fallible fallible().\n"
        + "31 code ? value\n"
        + "33 code ? value\n"
        + "35 bits ? value\n"
        # more: an `errdefer` payload, a payload ending at its switch's `}`
        # or at the `)` around it, destructured locals and an asm operand.
        + "43 log log().\n"
        + "50 w ? undeclared\n"
        + "55 len ? value\n",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
