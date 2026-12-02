# =============================================================================
# workspace -- the libraries a reference can resolve to, and the lookups.
# =============================================================================
#
# A workspace holds libraries (a name, the import name of its package and
# the names of the libraries it depends on) and their source files. Each
# file is indexed for its definitions when it is added (index.mojo), and a
# table is kept of what its names are:
#
#   top        a module-level name -> its global symbols (overloads in file
#              order);
#   members    `<type symbol>\x00<name>` -> the symbols a struct or trait
#              declares with that name (methods, fields, `comptime`s);
#   types      a definition's symbol -> the dotted name of its type, as the
#              source writes it: `x: T`, `var x = T(...)`, `comptime A = T`;
#   imports    the file's import bindings (imports.mojo).
#
# A library resolves names only through its deps closure: itself and every
# library its deps reach. A dotted module `p.a.b` is looked for in the
# library of that closure whose import name is `p`; a package no library of
# the closure is named is outside it (the standard library, or a library the
# target does not depend on), and what is imported from it is external.
#
# A lookup gives a Target: symbols (with, for a struct or trait, or a value
# whose type the source writes, that type, whose members an attribute looks
# up), a module, or why it is not one: a name nothing binds, a member a known
# module lacks, a name from outside the closure, or an attribute of a value
# whose type is not known or does not declare it (a possible reference,
# never a reference).
# =============================================================================

from std.collections import Dict

from kg_scip import SCIP_SUFFIX_NAMESPACE, ScipDescriptor, ScipDocument, ScipSymbol, format_symbol_id

from .imports import ImportBinding, import_bindings
from .index import SCIP_MOJO_SCHEME, _is_simple, index_mojo_source
from .lexer import TOKEN_NAME, Token, logical_lines
from .signature import is_op, matching_close, token_text

comptime _KIND_STRUCT: Int32 = 49
comptime _KIND_TRAIT: Int32 = 53

# The kinds of Target.
comptime T_SYMBOLS = 0
"""Global or local symbols."""
comptime T_MODULE = 1
"""A module of the closure."""
comptime T_MISSING = 2
"""A member a module or type of the closure does not have."""
comptime T_EXTERNAL = 3
"""A name from a package outside the closure."""
comptime T_UNBOUND = 4
"""A bare name nothing binds."""
comptime T_POSSIBLE = 5
"""An attribute of a value whose type is not known."""

# Imports that re-export through each other end after this many steps.
comptime _MAX_DEPTH = 16


struct Target(Copyable, Movable):
    """What a name resolves to (see the module header)."""

    var kind: Int
    var module: Int
    var symbols: List[String]
    var type_module: Int
    var type_symbol: String

    def __init__(out self, kind: Int, module: Int = -1):
        self.kind = kind
        self.module = module
        self.symbols = List[String]()
        self.type_module = -1
        self.type_symbol = String()

    def is_resolved(self) -> Bool:
        return self.kind == T_SYMBOLS or self.kind == T_MODULE


struct ModuleTable(Copyable, Movable):
    """One source file of a library, indexed (see the module header)."""

    var library: Int
    var module: String
    var symbol: String
    var relative_path: String
    var text: String
    var is_package: Bool
    var doc: ScipDocument
    var top: Dict[String, List[String]]
    var members: Dict[String, List[String]]
    var kinds: Dict[String, Int32]
    var types: Dict[String, List[String]]
    var imports: List[ImportBinding]
    var bindings: Dict[String, Int]
    var stars: List[Int]

    def __init__(
        out self,
        library: Int,
        var module: String,
        var symbol: String,
        var relative_path: String,
        var text: String,
        is_package: Bool,
        var doc: ScipDocument,
    ):
        self.library = library
        self.module = module^
        self.symbol = symbol^
        self.relative_path = relative_path^
        self.text = text^
        self.is_package = is_package
        self.doc = doc^
        self.top = Dict[String, List[String]]()
        self.members = Dict[String, List[String]]()
        self.kinds = Dict[String, Int32]()
        self.types = Dict[String, List[String]]()
        self.imports = List[ImportBinding]()
        self.bindings = Dict[String, Int]()
        self.stars = List[Int]()


struct _Library(Copyable, Movable):
    var name: String
    var import_name: String
    var deps: List[String]
    var modules: Dict[String, Int]
    var paths: Dict[String, Int]
    var closure: Dict[String, Int]

    def __init__(out self, var name: String, var import_name: String, var deps: List[String]):
        self.name = name^
        self.import_name = import_name^
        self.deps = deps^
        self.modules = Dict[String, Int]()
        self.paths = Dict[String, Int]()
        self.closure = Dict[String, Int]()


def _key(line: Int, col: Int) -> String:
    return String(line) + ":" + String(col)


def _chain(text: String, tokens: List[Token], start: Int, mut end: Int) -> List[String]:
    """The names of the dotted name at `start` (`a`, `a.b.c`), with `end`
    the index after it; none when `start` is not a name."""
    var out = List[String]()
    var i = start
    while i < len(tokens) and tokens[i].kind == TOKEN_NAME:
        out.append(token_text(text, tokens[i]))
        i += 1
        if i + 1 < len(tokens) and is_op(text, tokens[i], ".") and tokens[i + 1].kind == TOKEN_NAME:
            i += 1
        else:
            break
    end = i
    return out^


def _past_brackets(text: String, tokens: List[Token], i: Int, open: StaticString) -> Int:
    """`i`, or the index after the bracket group opening at `i` with `open`."""
    if i < len(tokens) and is_op(text, tokens[i], open):
        return matching_close(text, tokens, i) + 1
    return i


def declared_type(text: String, tokens: List[Token], at: Int) -> List[String]:
    """The dotted name of the type the definition named at token `at`
    declares: `x: T` (then the end, `=`, `,`, `)` or `]`), `x = T(...)`,
    `x = T[...]` or `x = T[...](...)` ending the line, or `x = T` ending it
    (an alias). None otherwise."""
    var n = len(tokens)
    var i = at + 1
    if i >= n:
        return List[String]()
    var end = i + 1
    if is_op(text, tokens[i], ":"):
        var names = _chain(text, tokens, i + 1, end)
        var e = _past_brackets(text, tokens, end, "[")
        if e >= n or is_op(text, tokens[e], "=") or is_op(text, tokens[e], ",") or is_op(text, tokens[e], ")") or is_op(
            text, tokens[e], "]"
        ):
            return names^
        return List[String]()
    if is_op(text, tokens[i], "="):
        var names = _chain(text, tokens, i + 1, end)
        var e = _past_brackets(text, tokens, _past_brackets(text, tokens, end, "["), "(")
        if e >= n:
            return names^
    return List[String]()


struct MojoWorkspace(Movable):
    """Libraries and their sources, for resolving references.

    Add each library with `add_library` and each of its source files with
    `add_source`, in any order; then `index_references` (refs.mojo) indexes
    a file with its references resolved through its library's deps closure.
    """

    var _libraries: List[_Library]
    var _library_at: Dict[String, Int]
    var _modules: List[ModuleTable]
    var _sealed: Bool

    def __init__(out self):
        self._libraries = List[_Library]()
        self._library_at = Dict[String, Int]()
        self._modules = List[ModuleTable]()
        self._sealed = False

    def add_library(mut self, name: String, import_name: String, deps: List[String]) raises:
        """Adds the library `name`, whose package is imported as
        `import_name` and which depends on the libraries named `deps` (its
        direct deps, or more of its closure: the closure is followed from
        them).

        Raises:
            An Error beginning `scip_mojo:` when a library of that name was
            added before or `import_name` is not a name of ASCII letters,
            digits and `_`.
        """
        if name in self._library_at:
            raise Error("scip_mojo: library `" + name + "` is added twice")
        if not _is_simple(import_name):
            raise Error(
                "scip_mojo: library `"
                + name
                + "`: import name `"
                + import_name
                + "` is not a name of ASCII letters, digits and `_`"
            )
        self._library_at[name] = len(self._libraries)
        self._libraries.append(_Library(name, import_name, deps.copy()))
        self._sealed = False

    def add_source(mut self, library: String, path: String, text: String, relative_path: String) raises:
        """Adds the source `text` of `library`: the file at `path` in its
        package (`mod.mojo`, `sub/__init__.mojo`), whose document is to say
        `relative_path`.

        Raises:
            An Error beginning `scip_mojo:` when `library` was not added,
            `path` is not a relative `.mojo` path of such names, or the library
            has that file already.
        """
        if library not in self._library_at:
            raise Error("scip_mojo: source `" + path + "` of library `" + library + "`, which was not added")
        var l = self._library_at[library]
        if not path.endswith(".mojo") or path.startswith("/"):
            raise Error("scip_mojo: library `" + library + "`: `" + path + "` is not a relative `.mojo` path")
        var stem = String(path[byte = 0 : path.byte_length() - 5])
        var parts = stem.split("/")
        var module = self._libraries[l].import_name
        var is_package = False
        for i in range(len(parts)):
            var p = String(parts[i])
            if i == len(parts) - 1 and p == "__init__":
                is_package = True
                break
            if not _is_simple(p):
                raise Error(
                    "scip_mojo: library `"
                    + library
                    + "`: `"
                    + path
                    + "` is not a path of names of ASCII letters, digits and `_`"
                )
            module += "." + p
        if path in self._libraries[l].paths:
            raise Error("scip_mojo: library `" + library + "`: source `" + path + "` is added twice")
        var descriptors = List[ScipDescriptor]()
        var mparts = module.split(".")
        for i in range(len(mparts)):
            descriptors.append(ScipDescriptor(String(mparts[i]), SCIP_SUFFIX_NAMESPACE))
        var symbol = format_symbol_id(ScipSymbol(SCIP_MOJO_SCHEME, "", "", descriptors^))
        var doc = index_mojo_source(relative_path, module, text).document.copy()
        var table = ModuleTable(l, module, symbol, relative_path, text, is_package, doc^)
        _fill(table)
        self._libraries[l].paths[path] = len(self._modules)
        self._libraries[l].modules[module] = len(self._modules)
        self._modules.append(table^)
        self._sealed = False

    # -- the closures -----------------------------------------------------------

    def seal(mut self) raises:
        """Computes every library's deps closure, once after a change.

        Raises:
            An Error beginning `scip_mojo:` when a library lists a dep the
            workspace does not hold, or its closure holds two libraries of
            one import name.
        """
        if self._sealed:
            return
        for l in range(len(self._libraries)):
            var closure = Dict[String, Int]()
            var queue: List[Int] = [l]
            var seen = Dict[Int, Bool]()
            seen[l] = True
            var k = 0
            while k < len(queue):
                var at = queue[k]
                k += 1
                ref lib = self._libraries[at]
                if lib.import_name in closure:
                    raise Error(
                        "scip_mojo: the deps closure of `"
                        + self._libraries[l].name
                        + "` holds two libraries imported as `"
                        + lib.import_name
                        + "`: `"
                        + self._libraries[closure[lib.import_name]].name
                        + "` and `"
                        + lib.name
                        + "`"
                    )
                closure[lib.import_name] = at
                for d in range(len(lib.deps)):
                    if lib.deps[d] not in self._library_at:
                        raise Error(
                            "scip_mojo: library `" + lib.name + "` depends on `" + lib.deps[d] + "`, which was not added"
                        )
                    var dep = self._library_at[lib.deps[d]]
                    if dep not in seen:
                        seen[dep] = True
                        queue.append(dep)
            self._libraries[l].closure = closure^
        self._sealed = True

    def module_of(self, library: String, path: String) raises -> Int:
        """The index of the module table of `path` in `library`.

        Raises:
            An Error beginning `scip_mojo:` when there is none.
        """
        if library not in self._library_at:
            raise Error("scip_mojo: library `" + library + "` was not added")
        ref lib = self._libraries[self._library_at[library]]
        if path not in lib.paths:
            raise Error("scip_mojo: library `" + library + "` has no source `" + path + "`")
        return lib.paths[path]

    # -- lookups ----------------------------------------------------------------

    def _module_index(self, library: Int, dotted: String) -> Int:
        """The module `dotted` in the closure of `library`: its index, -1
        when its package is in the closure but the module is not, -2 when
        its package is not in the closure."""
        var top = String(dotted.split(".")[0])
        ref closure = self._libraries[library].closure
        if top not in closure:
            return -2
        ref lib = self._libraries[closure.get(top, -1)]
        return lib.modules.get(dotted, -1)

    def symbols_target(self, m: Int, symbols: List[String], depth: Int) -> Target:
        """`symbols`, defined in module `m`, with the type whose members an
        attribute of them names."""
        var t = Target(T_SYMBOLS, m)
        t.symbols = symbols.copy()
        ref table = self._modules[m]
        var kind = table.kinds.get(symbols[0], Int32(0))
        if kind == _KIND_STRUCT or kind == _KIND_TRAIT:
            t.type_module = m
            t.type_symbol = symbols[0]
        elif symbols[0] in table.types:
            var of = self.chain_target(m, table.types.get(symbols[0], List[String]()), depth + 1)
            t.type_module = of.type_module
            t.type_symbol = of.type_symbol
        return t^

    def lookup(self, m: Int, name: String, depth: Int, member: Bool) -> Target:
        """`name` in module `m`: as a member of it (`from m import name`,
        `m.name`), or with `member` False as a bare name at its top level
        (no local is looked at)."""
        if depth >= _MAX_DEPTH:
            return Target(T_MISSING)
        ref table = self._modules[m]
        if name in table.top:
            return self.symbols_target(m, table.top.get(name, List[String]()), depth)
        if name in table.bindings:
            return self.binding_target(m, table.imports[table.bindings.get(name, 0)], depth + 1)
        for s in range(len(table.stars)):
            var t = self.binding_target(m, table.imports[table.stars[s]], depth + 1, name)
            if t.is_resolved():
                return t^
        if not member:
            return Target(T_UNBOUND)
        var sub = self._module_index(table.library, table.module + "." + name)
        if sub >= 0:
            return Target(T_MODULE, sub)
        return Target(T_MISSING)

    def binding_target(self, m: Int, b: ImportBinding, depth: Int, star_name: String = "") -> Target:
        """What the import binding `b` of module `m` names (for a star, the
        member `star_name` of its module)."""
        if b.module.byte_length() == 0:
            return Target(T_MISSING)
        var at = self._module_index(self._modules[m].library, b.module)
        if at == -2:
            return Target(T_EXTERNAL)
        if at == -1:
            return Target(T_MISSING)
        if b.member.byte_length() == 0:
            return Target(T_MODULE, at)
        if b.member == "*":
            return self.lookup(at, star_name, depth + 1, True)
        return self.lookup(at, b.member, depth + 1, True)

    def chain_target(self, m: Int, names: List[String], depth: Int) -> Target:
        """The dotted name `names` read at the top level of module `m`."""
        var t = self.lookup(m, names[0], depth, False)
        for k in range(1, len(names)):
            t = self.attribute(t, names[k], depth)
        return t^

    def attribute(self, receiver: Target, name: String, depth: Int) -> Target:
        """The attribute `name` of `receiver`."""
        if receiver.kind == T_MODULE:
            return self.lookup(receiver.module, name, depth + 1, True)
        if receiver.kind == T_EXTERNAL:
            return Target(T_EXTERNAL)
        if receiver.type_module < 0:
            return Target(T_POSSIBLE)
        ref table = self._modules[receiver.type_module]
        var key = receiver.type_symbol + "\x00" + name
        if key not in table.members:
            return Target(T_POSSIBLE)
        return self.symbols_target(receiver.type_module, table.members.get(key, List[String]()), depth + 1)


def _fill(mut table: ModuleTable) raises:
    """The tables of a module just indexed (see the module header)."""
    var doc = table.doc.copy()
    for s in range(len(doc.symbols)):
        table.kinds[doc.symbols[s].symbol] = doc.symbols[s].kind
    for s in range(len(doc.symbols)):
        ref info = doc.symbols[s]
        if info.symbol.startswith("local "):
            continue
        if info.enclosing_symbol == table.symbol:
            if info.display_name not in table.top:
                table.top[info.display_name] = List[String]()
            table.top[info.display_name].append(info.symbol)
            continue
        # A global not of the module is a member of a struct or trait.
        var key = info.enclosing_symbol + "\x00" + info.display_name
        if key not in table.members:
            table.members[key] = List[String]()
        table.members[key].append(info.symbol)
    var defined = Dict[String, String]()
    for o in range(len(doc.occurrences)):
        ref occ = doc.occurrences[o]
        defined[_key(Int(occ.range[0]), Int(occ.range[1]))] = occ.symbol
    var lines = logical_lines(table.text)
    for l in range(len(lines)):
        ref tokens = lines[l].tokens
        for k in range(len(tokens)):
            if tokens[k].kind != TOKEN_NAME:
                continue
            var key = _key(tokens[k].line, tokens[k].col)
            if key not in defined:
                continue
            var names = declared_type(table.text, tokens, k)
            if len(names) > 0:
                table.types[defined.get(key, String())] = names^
    table.imports = import_bindings(table.text, lines, table.module, table.is_package)
    for b in range(len(table.imports)):
        if table.imports[b].member == "*":
            table.stars.append(b)
        else:
            table.bindings[table.imports[b].local] = b
