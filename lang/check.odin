// Semantic checks, the same for every syntax: names refer to something, values have the right
// types, calls match what they call, procedures with a result return one on every path.
// The type of every expression ends up in tree.types, for backends.
// Declarations and statements are here; expressions and calls are in check_expressions.odin,
// generic procedures in check_generics.odin. Unparsed lines are skipped: their parse error was already reported.
package lang

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

Package_Member :: struct {
	name:        string,
	least, most: i32, // argument count; most = -1 for any
	result:      Type,
}

Known_Package :: struct {
	path:    string,
	members: []Package_Member,
}

// what backends know how to compile
KNOWN_PACKAGES := []Known_Package {
	{"core:fmt", {{"println", 0, -1, TYPE_NONE}, {"print", 0, -1, TYPE_NONE}}},
}

find_package :: proc(path: string) -> ^Known_Package {
	for &known in KNOWN_PACKAGES do if known.path == path do return &known
	return nil
}

// Is there a package written in funC under this name: declarations that came from it (tree.packages), or ones with
// `name_` in front, like `import "core:strings"` bringing in `strings_contains`
declares_package_names :: proc(tree: ^Tree, declarations: []Node_Id, name, prefix: string) -> bool {
	for tag in tree.packages do if atom_text(tree, tag.name) == name do return true
	alias := prefix
	for declaration in declarations {
		node := tree.nodes[declaration]
		if node.kind != .FunctionDeclaration && node.kind != .ConstantDeclaration do continue
		name := atom_text(tree, node.atom)
		if len(name) > len(alias) && name[len(alias)] == '_' && name[:len(alias)] == alias do return true
	}
	return false
}

// `import "core:fmt"` is used as `fmt`
package_alias :: proc(path: string) -> string {
	cut := max(strings.last_index_byte(path, ':'), strings.last_index_byte(path, '/'))
	return path[cut + 1:]
}

// names that are always there and can't be declared again. `context` is the one that is a variable: assigning to its
// fields changes what the rest of the block (and everything it calls) sees
CONSTANTS :: [?]string{"true", "false", "nil", "context"}

// what `context` holds, and the type of each field
Context_Field :: struct {
	name: string,
	type: Type,
}

CONTEXT_FIELDS := [?]Context_Field{{"allocator", TYPE_ALLOCATOR}, {"user_ptr", Type(Type_Kind.RawPtr)}}

// The procedures the language itself provides: one row each, for the checker and every backend.
// A new one is a row here, a case in check_builtin and a case in a backend's builtin_value.
Builtin :: struct {
	name:        string,
	least, most: int, // argument count; most = -1 for any
	// the first argument is a pointer to a dynamic array (`&items`): the procedure changes it
	on_array:    bool,
}

BUILTINS := [?]Builtin {
	{"len", 1, 1, false}, {"cap", 1, 1, false}, {"new", 1, 2, false}, {"free", 1, 2, false},
	{"make", 1, 3, false}, {"delete", 1, 2, false},
	{"append", 2, -1, true}, {"pop", 1, 1, true}, {"clear", 1, 1, true},
	{"reserve", 2, 2, true}, {"resize", 2, 2, true}, {"inject_at", 3, 3, true},
	{"ordered_remove", 2, 2, true}, {"unordered_remove", 2, 2, true},
	{"incl", 2, 2, false}, {"excl", 2, 2, false},
	{"cast", 2, 2, false}, {"delete_key", 2, 2, false}, {"expect", 1, 2, false}, {"expect_equal", 2, 2, false},
	{"heap_allocator", 0, 0, false}, {"arena_allocator", 1, 1, false}, {"arena_reset", 1, 1, false}, {"arena_destroy", 1, 1, false},
}

find_builtin :: proc(name: string) -> ^Builtin {
	for &builtin in BUILTINS do if builtin.name == name do return &builtin
	return nil
}

Symbol_Kind :: enum u8 {
	Package,
	Procedure,
	Variable,
	Constant,
	Type_Name, // a declared type, or a type parameter bound by an instance
}

Symbol :: struct {
	name:     Atom,
	kind:     Symbol_Kind,
	node:     Node_Id, // the declaration; 0 for constants like `true` and for type parameters
	type:     Type, // a variable's or constant's type, the type a Type_Name stands for
	shadowed: i32, // the symbol of the same name that this one hides, as an index into Checker.symbols plus one; 0 for none
	owner:     Atom, // the package a declaration came from (resolve_packages), as the file names it; 0 for the file's own
	qualified: bool, // `import rl "..."`: reached only as `rl.Name`, and by the package's own code
	resolved:  bool, // a Package whose declarations are in the file (written in funC), so a member it lacks is an error
	used:      bool, // looked up at least once: what is never used gets a warning
}

Checker :: struct {
	tree:         ^Tree,
	// all scopes on one stack: a scope is the length to leave it at when it ends (pop_scope)
	symbols:      [dynamic]Symbol,
	// by name: the newest symbol that has it, as an index into `symbols` plus one, 0 for none. A name is found in one
	// step instead of by walking the stack, and the symbol it hides is `shadowed`
	innermost:    [dynamic]i32,
	// symbols in this range can't be seen: a procedure literal or a generic instance sees only the file's own names
	hidden_start: int,
	hidden_end:   int,
	reserved:     [len(CONSTANTS)]Atom, // `true`, `false`, `nil` and `context` as atoms
	diagnostics:  ^[dynamic]Diagnostic,
	temporary:    runtime.Allocator, // scratch, gone when check returns
	procedure:    Node_Id, // the one whose body is being checked
	result:       Type, // what it returns, None if nothing
	loops:        int, // how many loops and switches enclose the statement being checked
	breakables:   int,
	variadic_allowed: Node_Id, // the `..T` the parameter being resolved may be
	or_return_allowed: Node_Id, // the one `or_return` the statement being checked may hold: the whole of its right side
	file_symbols: int, // how many symbols are the file's own: what an instantiated procedure sees
	owner:        Atom, // the package whose declaration is being checked: its own names come first. 0 for the file
	package_symbols: map[Atom]int, // the symbol of each package name, as an index into `symbols`: using what a flat import brought in uses the import
	instances:    int, // how many generic instances are being checked: their locals are not warned about, once per instance
	package_of:   map[Node_Id]Package_Declaration, // from tree.packages
}

check :: proc(tree: ^Tree, root: Node_Id, diagnostics: ^[dynamic]Diagnostic) {
	zone(.Check)
	if root == 0 do return
	scratch := scratch_begin()
	defer scratch_end(scratch)
	checker := Checker {
		tree        = tree,
		symbols     = make([dynamic]Symbol, 0, 64, scratch.allocator),
		innermost   = make([dynamic]i32, len(tree.atoms.text), scratch.allocator),
		diagnostics = diagnostics,
		temporary   = scratch.allocator,
	}
	grow_columns(tree)
	checker.package_of = make(map[Node_Id]Package_Declaration, len(tree.packages), scratch.allocator)
	checker.package_symbols = make(map[Atom]int, scratch.allocator)
	for tag in tree.packages do checker.package_of[tag.declaration] = tag
	for name, index in CONSTANTS {
		checker.reserved[index] = intern(&tree.atoms, name)
		switch name {
		case "context": push_symbol(&checker, {name = checker.reserved[index], kind = .Variable, type = TYPE_CONTEXT})
		case "nil":     push_symbol(&checker, {name = checker.reserved[index], kind = .Constant, type = TYPE_NIL})
		case:           push_symbol(&checker, {name = checker.reserved[index], kind = .Constant, type = TYPE_BOOL})
		}
	}
	file_scope := len(checker.symbols)
	// directives are checked as themselves; every other pass sees the declarations they're attached to
	declarations := list_unwrapped(tree, tree.nodes[root].slots[0], scratch.allocator)

	// Names first: imports, procedures and types are visible everywhere, in any order
	for declaration in declarations {
		node := tree.nodes[declaration]
		#partial switch node.kind {
		case .Import:
			path := atom_text(tree, node.atom)
			name := import_name(tree, declaration)
			if find_package(path) == nil && !declares_package_names(tree, declarations, name, package_alias(path)) do report(&checker, .Unknown_Package, declaration, path)
			symbols_before := len(checker.symbols)
			declare(&checker, file_scope, intern(&tree.atoms, name), .Package, declaration, TYPE_INVALID)
			if len(checker.symbols) > symbols_before {
				checker.symbols[symbols_before].resolved = find_package(path) == nil && declares_package_names(tree, declarations, name, package_alias(path))
				checker.package_symbols[checker.symbols[symbols_before].name] = symbols_before
			}
		case .FunctionDeclaration:
			declare_in_file(&checker, file_scope, declaration, .Procedure, TYPE_INVALID)
		case .StructDeclaration, .UnionDeclaration, .EnumDeclaration, .BitSetDeclaration, .DistinctDeclaration:
			if is_generic_record(tree, declaration) {
				// a template: no type of its own, only the instances that uses ask for (check_generics.odin)
				declare_in_file(&checker, file_scope, declaration, .Type_Name, TYPE_INVALID)
				continue
			}
			type := intern_type(tree, DECLARED_TYPE_KINDS[node.kind], 0, 0, declaration)
			tree.types[declaration] = type
			declare_in_file(&checker, file_scope, declaration, .Type_Name, type)
		case .AliasDeclaration:
			tree.types[declaration] = TYPE_NIL // not worked out yet: named_type does it when the name is first used
			declare_in_file(&checker, file_scope, declaration, .Type_Name, TYPE_INVALID)
		}
	}
	// then constants, which array lengths and enum values may use; then what the types are made of,
	// the procedures' signatures, and the variables, which exist from where they're declared
	for declaration in declarations do if tree.nodes[declaration].kind == .ConstantDeclaration {
		enter_package(&checker, declaration)
		check_constant(&checker, file_scope, declaration)
	}
	enter_package(&checker, 0)
	check_directives(&checker, tree.nodes[root].slots[0])
	for declaration in declarations {
		if tree.nodes[declaration].kind == .AliasDeclaration {
			enter_package(&checker, declaration)
			named_type(&checker, Symbol{kind = .Type_Name, node = declaration})
		}
	}
	for declaration in declarations {
		enter_package(&checker, declaration)
		check_type_declaration(&checker, declaration)
	}
	for declaration in declarations {
		if tree.nodes[declaration].kind == .FunctionDeclaration && !is_generic(tree, declaration) {
			enter_package(&checker, declaration)
			check_signature(&checker, declaration)
		}
	}
	for declaration in declarations {
		#partial switch tree.nodes[declaration].kind {
		case .VariableDeclaration, .TypedVariable:
			enter_package(&checker, declaration)
			check_variable(&checker, file_scope, declaration)
			checker.file_symbols = len(checker.symbols)
		}
	}
	checker.file_symbols = len(checker.symbols)
	for declaration in declarations {
		if tree.nodes[declaration].kind == .FunctionDeclaration && !is_generic(tree, declaration) {
			enter_package(&checker, declaration)
			check_procedure(&checker, declaration)
		}
	}
	enter_package(&checker, 0)
	warn_unused_imports(&checker)
	// found as scopes ended, innermost first: in the order of the file is how they are read
	slice.stable_sort_by(tree.warnings[:], proc(a, b: Diagnostic) -> bool {return a.start < b.start})
}

// an `import` that nothing in the file reaches: not the name of the package, and none of what a flat import brought in
warn_unused_imports :: proc(checker: ^Checker) {
	for symbol in checker.symbols[:] do if symbol.kind == .Package && !symbol.used && symbol.node != 0 && symbol.node not_in checker.package_of {
		report_warning(checker, .Unused_Import, symbol.node, atom_text(checker.tree, symbol.name))
	}
}

// from here on a name is looked up from inside the package `declaration` came from (the file itself for 0)
enter_package :: proc(checker: ^Checker, declaration: Node_Id) {
	checker.owner = checker.package_of[declaration].name if declaration != 0 else 0
}

// a name declared at file scope, tagged with the package it came from
declare_in_file :: proc(checker: ^Checker, file_scope: int, declaration: Node_Id, kind: Symbol_Kind, type: Type) {
	tag := checker.package_of[declaration]
	declare(checker, file_scope, checker.tree.nodes[declaration].atom, kind, declaration, type, tag.name, tag.qualified)
}

DECLARED_TYPE_KINDS := #partial [Node_Kind]Type_Kind {
	.StructDeclaration   = .Struct,
	.UnionDeclaration    = .Union,
	.EnumDeclaration     = .Enum,
	.BitSetDeclaration   = .Bit_Set,
	.DistinctDeclaration = .Distinct,
}

// a node can be added after the columns were sized, by instantiating a generic procedure
grow_columns :: proc(tree: ^Tree) {
	resize(&tree.types, len(tree.nodes))
	resize(&tree.targets, len(tree.nodes))
	resize(&tree.calls, len(tree.nodes))
}

// ---- reporting ----

report :: proc(checker: ^Checker, code: Diagnostic_Code, node: Node_Id, name: string, detail := "") -> ^Diagnostic {
	nodes := checker.tree.nodes
	append(checker.diagnostics, Diagnostic{code = code, start = nodes[node].start, end = nodes[node].end, name = name, detail = detail})
	return &checker.diagnostics[len(checker.diagnostics) - 1]
}

// a message about types; it lives in the tree, like the diagnostic
type_error :: proc(checker: ^Checker, node: Node_Id, format: string, args: ..any) -> ^Diagnostic {
	return report(checker, .Type_Error, node, "", fmt.aprintf(format, ..args, allocator = tree_allocator(checker.tree)))
}

// text for a label or a help line, kept as long as the tree
note :: proc(checker: ^Checker, format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = tree_allocator(checker.tree))
}

// a name that isn't defined, with the closest one that is as a suggestion
undefined_name :: proc(checker: ^Checker, node: Node_Id, name: string) {
	diagnostic := report(checker, .Undefined_Name, node, name)
	diagnostic.label = "not found in this scope"
	candidates := make([dynamic]string, checker.temporary)
	for symbol, index in checker.symbols do if is_visible(checker, index) && (symbol.node != 0 || symbol.kind != .Constant) {
		append(&candidates, atom_text(checker.tree, symbol.name))
	}
	for builtin in BUILTINS do append(&candidates, builtin.name)
	for primitive in Type_Kind.Bool ..= Type_Kind.Context do append(&candidates, PRIMITIVE_NAMES[primitive])
	suggest_similar(checker, diagnostic, "name", name, candidates[:])
}

// "expected `int`, found a string", for the label under a value of the wrong type
mismatch_label :: proc(checker: ^Checker, want, have: Type) -> string {
	return note(checker, "expected %s, found %s", phrase(checker, want), phrase(checker, have))
}

// "mismatched types" under `node`, labelled with what was wanted and what it is, and a help line built from `format`
mismatch :: proc(checker: ^Checker, node: Node_Id, want, have: Type, format: string, args: ..any) {
	diagnostic := type_error(checker, node, "mismatched types")
	diagnostic.label = mismatch_label(checker, want, have)
	diagnostic.help = note(checker, format, ..args)
}

// puts "a similar name exists: `x`" on `diagnostic` when one of `names` is close to `name`; `what` is the word for them
suggest_similar :: proc(checker: ^Checker, diagnostic: ^Diagnostic, what, name: string, names: []string) {
	if similar, found := closest_name(name, names); found do diagnostic.help = note(checker, "a similar %s exists: `%s`", what, similar)
}

// the type a pointer points to, or invalid when `type` is not a pointer
pointee :: proc(tree: ^Tree, type: Type) -> Type {
	if underlying_kind(tree, type) != .Pointer do return TYPE_INVALID
	return underlying(tree, type_element(tree, underlying(tree, type)))
}

// "an int", "a `[5]f32`"
phrase :: proc(checker: ^Checker, type: Type) -> string {
	return type_phrase(checker.tree, type)
}

// ---- scopes ----

// puts a symbol on the stack as the newest one of its name
push_symbol :: proc(checker: ^Checker, symbol: Symbol) {
	// names interned after the checker began (a package's alias) have no slot yet
	if int(symbol.name) >= len(checker.innermost) do resize(&checker.innermost, int(symbol.name) + 64)
	symbol := symbol
	symbol.shadowed = checker.innermost[symbol.name]
	append(&checker.symbols, symbol)
	checker.innermost[symbol.name] = i32(len(checker.symbols))
}

// the end of a scope: its names go, and what they hid is in sight again. A variable that was declared and never looked at
// gets a warning (not one starting with `_`, not in a generic instance where it would be said once for each)
pop_scope :: proc(checker: ^Checker, scope_start: int) {
	#reverse for symbol in checker.symbols[scope_start:] {
		checker.innermost[symbol.name] = symbol.shadowed
		if symbol.kind == .Variable && !symbol.used && symbol.node != 0 && checker.instances == 0 && checker.owner == 0 {
			kind := checker.tree.nodes[symbol.node].kind
			name := atom_text(checker.tree, symbol.name)
			if (kind == .VariableDeclaration || kind == .TypedVariable) && !strings.has_prefix(name, "_") do report_warning(checker, .Unused_Variable, symbol.node, name)
		}
	}
	resize(&checker.symbols, scope_start)
}

// a warning goes in tree.warnings, in the order found, apart from the errors
report_warning :: proc(checker: ^Checker, code: Diagnostic_Code, node: Node_Id, name: string) {
	nodes := checker.tree.nodes
	append(&checker.tree.warnings, Diagnostic{code = code, severity = .Warning, start = nodes[node].start, end = nodes[node].end, name = name})
}

is_visible :: proc(checker: ^Checker, index: int) -> bool {
	return index < checker.hidden_start || index >= checker.hidden_end
}

// `scope_start` is where the scope being filled began: a name twice in it is a mistake, a name in an outer one is not.
// Two packages can each have a `Color` when one of them is reached by an alias, but C has one namespace: unless
// both come from a header (`#foreign`), the second is refused
declare :: proc(checker: ^Checker, scope_start: int, name: Atom, kind: Symbol_Kind, node: Node_Id, type: Type, owner := Atom(0), qualified := false) {
	for reserved in checker.reserved {
		if name == reserved {
			report(checker, .Reserved_Name, node, atom_text(checker.tree, name))
			return
		}
	}
	if int(name) < len(checker.innermost) {
		for next := int(checker.innermost[name]); next > scope_start; next = int(checker.symbols[next - 1].shadowed) {
			earlier := checker.symbols[next - 1]
			if earlier.owner == owner || (!earlier.qualified && !qualified) {
				report(checker, .Duplicate_Name, node, atom_text(checker.tree, name))
				return
			}
			if !both_foreign(checker.tree, earlier.node, node) {
				diagnostic := report(checker, .Duplicate_Name, node, atom_text(checker.tree, name))
				diagnostic.help = note(checker, "C has one namespace: this and the `%s` of package `%s` would be the same name there", atom_text(checker.tree, name), atom_text(checker.tree, earlier.owner))
				return
			}
		}
	}
	push_symbol(checker, {name = name, kind = kind, node = node, type = type, owner = owner, qualified = qualified})
}

both_foreign :: proc(tree: ^Tree, first, second: Node_Id) -> bool {
	return first != 0 && second != 0 && .Foreign in tree.nodes[first].flags && .Foreign in tree.nodes[second].flags
}

// The symbol a name stands for here. Inside a package its own names come first, so its code says `Color` and
// means its own whatever the importing file declares; the file sees what isn't hidden behind an alias
lookup :: proc(checker: ^Checker, name: Atom) -> (Symbol, bool) {
	if int(name) >= len(checker.innermost) do return {}, false
	if checker.owner != 0 do for index := int(checker.innermost[name]) - 1; index >= 0; index = int(checker.symbols[index].shadowed) - 1 {
		if is_visible(checker, index) && checker.symbols[index].owner == checker.owner do return use_symbol(checker, index), true
	}
	for index := int(checker.innermost[name]) - 1; index >= 0; index = int(checker.symbols[index].shadowed) - 1 {
		symbol := checker.symbols[index]
		if is_visible(checker, index) && !(symbol.qualified && symbol.owner != checker.owner) do return use_symbol(checker, index), true
	}
	return {}, false
}

// the symbol, now that something looked at it. What a flat import brought in uses the import it came with
use_symbol :: proc(checker: ^Checker, index: int) -> Symbol {
	checker.symbols[index].used = true
	symbol := checker.symbols[index]
	if symbol.owner != 0 && symbol.owner != checker.owner {
		if package_index, found := checker.package_symbols[symbol.owner]; found do checker.symbols[package_index].used = true
	}
	return symbol
}

// `rl.Color`: the symbol `name` in the package the file calls `owner`
lookup_in_package :: proc(checker: ^Checker, owner, name: Atom) -> (Symbol, bool) {
	if int(name) >= len(checker.innermost) do return {}, false
	for index := int(checker.innermost[name]) - 1; index >= 0; index = int(checker.symbols[index].shadowed) - 1 {
		if is_visible(checker, index) && checker.symbols[index].owner == owner do return use_symbol(checker, index), true
	}
	return {}, false
}

// ---- types ----

resolve_type :: proc(checker: ^Checker, type_node: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[type_node]
	type := TYPE_INVALID
	#partial switch node.kind {
	case .GenericType:
		type = generic_type(checker, type_node, node.atom, list_items(tree, node.slots[0]))
	case .Type, .PolymorphicType:
		name := atom_text(tree, node.atom)
		if symbol, found := lookup(checker, node.atom); found && symbol.kind == .Type_Name {
			type = named_type_of_name(checker, type_node, symbol)
		} else if primitive, is_primitive := primitive_type(name); is_primitive {
			type = primitive
		} else {
			unknown_type(checker, type_node, name)
		}
	case .QualifiedType:
		type = qualified_type(checker, type_node, Node_Id(node.slots[0]), node.atom)
	case .ArrayType, .SoaArrayType:
		element := resolve_type(checker, Node_Id(node.slots[1]))
		length, ok := constant_integer(checker, Node_Id(node.slots[0]))
		switch {
		case !ok || length <= 0 || length > 1 << 30:
			type_error(checker, Node_Id(node.slots[0]), "an array length must be a constant integer above zero")
		case node.kind == .SoaArrayType && underlying_kind(tree, element) != .Struct && element != TYPE_INVALID:
			type_error(checker, type_node, "`#soa` arrays hold structs, not %s", phrase(checker, element))
		case:
			type = intern_type(tree, node.kind == .ArrayType ? .Array : .Soa_Array, element, u32(length))
		}
	case .SliceType:
		type = intern_type(tree, .Slice, resolve_type(checker, Node_Id(node.slots[0])))
	case .VariadicType:
		if checker.variadic_allowed != type_node do type_error(checker, type_node, "`..T` is the type of a procedure's last parameter")
		type = intern_type(tree, .Slice, resolve_type(checker, Node_Id(node.slots[0])))
	case .DynamicArrayType:
		type = intern_type(tree, .Dynamic_Array, resolve_type(checker, Node_Id(node.slots[0])))
	case .MapType:
		key := resolve_type(checker, Node_Id(node.slots[0]))
		value := resolve_type(checker, Node_Id(node.slots[1]))
		if key != TYPE_INVALID && !hashable(underlying_kind(tree, key)) {
			type_error(checker, Node_Id(node.slots[0]), "a map is keyed by an integer, a bool, an enum or a string, not %s", phrase(checker, key))
		} else if key != TYPE_INVALID && value != TYPE_INVALID {
			type = intern_type(tree, .Map, value, u32(key))
		}
	case .PointerType:
		type = intern_type(tree, .Pointer, resolve_type(checker, Node_Id(node.slots[0])))
	case .ProcedureType:
		parameters := make([]Type, len(list_items(tree, node.slots[0])), checker.temporary)
		for parameter, index in list_items(tree, node.slots[0]) do parameters[index] = resolve_type(checker, parameter)
		result := TYPE_NONE
		if node.slots[1] != 0 do result = resolve_type(checker, Node_Id(node.slots[1]))
		type = procedure_type(tree, parameters, result)
	case .TupleType:
		members := make([]Type, len(list_items(tree, node.slots[0])), checker.temporary)
		for member, index in list_items(tree, node.slots[0]) do members[index] = resolve_type(checker, member)
		type = tuple_type(tree, members)
	}
	tree.types[type_node] = type
	return type
}

// the type a name written in a type position stands for. A generic struct or union is not a type until it has its arguments
named_type_of_name :: proc(checker: ^Checker, node: Node_Id, symbol: Symbol) -> Type {
	if symbol.node != 0 && is_generic_record(checker.tree, symbol.node) {
		name := atom_text(checker.tree, symbol.name)
		type_error(checker, node, "`%s` is generic: write its arguments, like `%s(...)`", name, name)
		return TYPE_INVALID
	}
	return named_type(checker, symbol)
}

// the symbol an identifier names when it names a package: the `rl` of `rl.Color`
package_named :: proc(checker: ^Checker, base: Node_Id) -> (symbol: Symbol, ok: bool) {
	if checker.tree.nodes[base].kind != .Identifier do return {}, false
	symbol, ok = lookup(checker, checker.tree.nodes[base].atom)
	return symbol, ok && symbol.kind == .Package
}

// `rl.Color` as a type, written as a type (`QualifiedType`) or where an expression is (a `Selector`)
qualified_type :: proc(checker: ^Checker, node, base: Node_Id, name: Atom) -> Type {
	package_symbol, is_package := package_named(checker, base)
	if !is_package {
		report(checker, .Not_A_Package, base, atom_text(checker.tree, checker.tree.nodes[base].atom))
		return TYPE_INVALID
	}
	if member, found := lookup_in_package(checker, package_symbol.name, name); found && member.kind == .Type_Name {
		return named_type(checker, member)
	}
	unknown_member(checker, node, package_symbol, name)
	return TYPE_INVALID
}

// `package `rl` has no `Colour``, with the closest name it does have
unknown_member :: proc(checker: ^Checker, node: Node_Id, package_symbol: Symbol, name: Atom) {
	tree := checker.tree
	diagnostic := report(checker, .Unknown_Member, node, atom_text(tree, package_symbol.name), atom_text(tree, name))
	diagnostic.label = "not found in this package"
	candidates := make([dynamic]string, checker.temporary)
	for symbol, index in checker.symbols do if symbol.owner == package_symbol.name && is_visible(checker, index) {
		append(&candidates, atom_text(tree, symbol.name))
	}
	suggest_similar(checker, diagnostic, "member", atom_text(tree, name), candidates[:])
}

// the type a name stands for. An alias is worked out the first time it's used, wherever in the file that is
named_type :: proc(checker: ^Checker, symbol: Symbol) -> Type {
	tree := checker.tree
	if symbol.node == 0 || tree.nodes[symbol.node].kind != .AliasDeclaration do return symbol.type
	alias := symbol.node
	switch tree.types[alias] {
	case TYPE_NIL: // not worked out yet
		tree.types[alias] = TYPE_NONE // working on it: meeting it again means it's defined in terms of itself
		outer_package := checker.owner
		enter_package(checker, alias) // in the package it was written in
		resolved := resolve_type(checker, Node_Id(tree.nodes[alias].slots[0])) // first: a generic type's instance grows tree.types
		tree.types[alias] = resolved
		checker.owner = outer_package
	case TYPE_NONE:
		type_error(checker, alias, "`%s` is defined in terms of itself", atom_text(tree, tree.nodes[alias].atom))
		return TYPE_INVALID
	}
	return tree.types[alias]
}

primitive_type :: proc(name: string) -> (Type, bool) {
	if name == "rune" do return TYPE_I32, true // a character's number: an i32
	for kind in Type_Kind.Bool ..= Type_Kind.Context do if PRIMITIVE_NAMES[kind] == name do return Type(kind), true
	return TYPE_INVALID, false
}

// a type written where an expression is expected, like the argument of `new(Point)`: a name or a type
resolve_type_argument :: proc(checker: ^Checker, argument: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[argument]
 	if node.kind == .PolymorphicType do return resolve_type(checker, argument)
	// `Pair(i32, f32)` where an expression is: a call whose callee is a generic type
	if node.kind == .FunctionCall && tree.nodes[node.slots[0]].kind == .Identifier {
		callee := tree.nodes[node.slots[0]]
		if symbol, found := lookup(checker, callee.atom); found && symbol.kind == .Type_Name && symbol.node != 0 && is_generic_record(tree, symbol.node) {
			type := generic_type(checker, argument, callee.atom, list_items(tree, node.slots[1]))
			tree.types[argument] = type
			return type
		}
	}
	if node.kind == .Identifier {
		name := atom_text(tree, node.atom)
		type := TYPE_INVALID
		if symbol, found := lookup(checker, node.atom); found && symbol.kind == .Type_Name {
			type = named_type_of_name(checker, argument, symbol)
		} else if name == "nil" && found {
			type = TYPE_NIL // `case nil:` in a union switch
		} else if primitive, is_primitive := primitive_type(name); is_primitive {
			type = primitive
		} else {
			unknown_type(checker, argument, name)
		}
		tree.types[argument] = type
		return type
	}
	if node.kind == .Selector && tree.nodes[node.slots[0]].kind == .Identifier {
		type := qualified_type(checker, argument, Node_Id(node.slots[0]), node.atom)
		tree.types[argument] = type
		return type
	}
	if node.kind in TYPE_ARGUMENT do return resolve_type(checker, argument)
	type_error(checker, argument, "expected a type here")
	return TYPE_INVALID
}

// what the types declared at file scope are made of
check_type_declaration :: proc(checker: ^Checker, declaration: Node_Id) {
	tree := checker.tree
	node := tree.nodes[declaration]
	type := tree.types[declaration]
	if is_generic_record(tree, declaration) do return
	#partial switch node.kind {
	case .StructDeclaration:
		for field in list_items(tree, node.slots[0]) {
			resolved := resolve_type(checker, Node_Id(tree.nodes[field].slots[0]))
			tree.types[field] = resolved
			check_unique_member(checker, type, field)
		}
	case .UnionDeclaration:
		variants := list_items(tree, node.slots[0])
		for variant, index in variants {
			resolved := resolve_type(checker, variant)
			for earlier in variants[:index] do if tree.types[earlier] == resolved && resolved != TYPE_INVALID {
				type_error(checker, variant, "`%s` is listed twice in `%s`", type_text(tree, resolved), type_name(tree, type))
			}
		}
	case .EnumDeclaration:
		for member in list_items(tree, node.slots[0]) {
			tree.types[member] = type
			check_unique_member(checker, type, member)
			if value := Node_Id(tree.nodes[member].slots[0]); value != 0 {
				if _, ok := constant_integer(checker, value); !ok do type_error(checker, value, "an enum value must be a constant integer")
			}
		}
	case .BitSetDeclaration:
		element := resolve_type(checker, Node_Id(node.slots[0]))
		if element != TYPE_INVALID && type_kind(tree, element) != .Enum {
			type_error(checker, Node_Id(node.slots[0]), "a `bit_set` holds the members of an enum, not %s", phrase(checker, element))
			element = TYPE_INVALID
		}
		tree.type_entries[type].element = element
	case .DistinctDeclaration:
		base := resolve_type(checker, Node_Id(node.slots[0])) // first: it may add types, and move the table
		tree.type_entries[type].element = base
	}
}

// a field or member name may be used once in its struct or enum
check_unique_member :: proc(checker: ^Checker, type: Type, member: Node_Id) {
	tree := checker.tree
	name := atom_text(tree, tree.nodes[member].atom)
	for earlier in type_members(tree, type) {
		if earlier == member do return
		if atom_text(tree, tree.nodes[earlier].atom) == name {
			report(checker, .Duplicate_Name, member, name)
			return
		}
	}
}

// the value of an expression made of integer literals, named constants and operators
constant_integer :: proc(checker: ^Checker, expression: Node_Id, depth := 0) -> (value: i64, ok: bool) {
	tree := checker.tree
	node := tree.nodes[expression]
	if depth > 32 do return 0, false
	#partial switch node.kind {
	case .IntegerLiteral:
		return parse_integer(atom_text(tree, node.atom))
	case .Identifier, .PolymorphicType:
		name := atom_text(tree, node.atom)
		if name == "true" || name == "false" do return name == "true" ? 1 : 0, true
		symbol, found := lookup(checker, node.atom)
		if !found || symbol.kind != .Constant || symbol.node == 0 do return 0, false
		return constant_integer(checker, Node_Id(tree.nodes[symbol.node].slots[0]), depth + 1)
	case .Negate:
		operand := constant_integer(checker, Node_Id(node.slots[0]), depth + 1) or_return
		return -operand, true
	case .Not:
		operand := constant_integer(checker, Node_Id(node.slots[0]), depth + 1) or_return
		return operand == 0 ? 1 : 0, true
	case .Equal, .NotEqual, .Less, .LessEqual, .Greater, .GreaterEqual, .And, .Or:
		left := constant_integer(checker, Node_Id(node.slots[0]), depth + 1) or_return
		right := constant_integer(checker, Node_Id(node.slots[1]), depth + 1) or_return
		result: bool
		#partial switch node.kind {
		case .Equal:        result = left == right
		case .NotEqual:     result = left != right
		case .Less:         result = left < right
		case .LessEqual:    result = left <= right
		case .Greater:      result = left > right
		case .GreaterEqual: result = left >= right
		case .And:          result = left != 0 && right != 0
		case .Or:           result = left != 0 || right != 0
		}
		return result ? 1 : 0, true
	case .Add, .Subtract, .Multiply, .Divide, .Remainder, .ShiftLeft, .ShiftRight, .BitAnd, .BitOr, .BitXor:
		left := constant_integer(checker, Node_Id(node.slots[0]), depth + 1) or_return
		right := constant_integer(checker, Node_Id(node.slots[1]), depth + 1) or_return
		#partial switch node.kind {
		case .Add:        return left + right, true
		case .Subtract:   return left - right, true
		case .Multiply:   return left * right, true
		case .Divide:     return right != 0 ? left / right : 0, right != 0
		case .Remainder:  return right != 0 ? left % right : 0, right != 0
		case .ShiftLeft:  return left << uint(right & 63), true
		case .ShiftRight: return left >> uint(right & 63), true
		case .BitAnd:     return left & right, true
		case .BitOr:      return left | right, true
		case .BitXor:     return left ~ right, true
		}
	}
	return 0, false
}

// ---- declarations ----

check_constant :: proc(checker: ^Checker, scope_start: int, declaration: Node_Id) {
	tree := checker.tree
	node := tree.nodes[declaration]
	type := check_value(checker, Node_Id(node.slots[0]))
	tree.types[declaration] = type
	tag := checker.package_of[declaration]
	declare(checker, scope_start, node.atom, .Constant, declaration, type, tag.name, tag.qualified)
}

// `x := value` and `x: type = value`; the new name exists after its value, so `x := x` is the outer x
check_variable :: proc(checker: ^Checker, scope_start: int, declaration: Node_Id) {
	tree := checker.tree
	node := tree.nodes[declaration]
	type: Type
	if node.kind == .TypedVariable {
		type = resolve_type(checker, Node_Id(node.slots[0]))
		if value := Node_Id(node.slots[1]); value != 0 {
			have := check_value(checker, value, type)
			if !assignable(checker, type, value, have) {
				mismatch(checker, value, type, have, "`%s` is declared as %s", atom_text(tree, node.atom), phrase(checker, type))
			}
		}
	} else {
		type = check_value(checker, Node_Id(node.slots[0]))
		if type_kind(tree, type) == .Tuple {
			type_error(checker, Node_Id(node.slots[0]), "this gives %d values: write a name for each, like `a, b := ...`", len(procedure_parameters(tree, type)))
			type = TYPE_INVALID
		}
		if type == TYPE_NIL {
			type_error(checker, Node_Id(node.slots[0]), "`nil` has no type of its own: write the type, like `p: ^int`")
			type = TYPE_INVALID
		}
	}
	tree.types[declaration] = type
	tag := checker.package_of[declaration]
	declare(checker, scope_start, node.atom, .Variable, declaration, type, tag.name, tag.qualified)
}

// the parameter and result types, before any body: calls can come before the declaration
check_signature :: proc(checker: ^Checker, procedure: Node_Id) {
	tree := checker.tree
	node := tree.nodes[procedure]
	parameters := list_items(tree, node.slots[0])
	for parameter, index in parameters {
		// only the last parameter may be `..T`
		if index == len(parameters) - 1 do checker.variadic_allowed = Node_Id(tree.nodes[parameter].slots[0])
		// resolved first: making an instance of a generic type grows tree.types, and the slot to write must be found after
		resolved := resolve_type(checker, Node_Id(tree.nodes[parameter].slots[0]))
		tree.types[parameter] = resolved
		checker.variadic_allowed = 0
	}
	result := Node_Id(node.slots[2])
	result_type := result != 0 ? resolve_type(checker, result) : TYPE_NONE
	tree.types[procedure] = result_type
	if atom_text(tree, node.atom) == "main" && (len(parameters) > 0 || result != 0) {
		type_error(checker, result != 0 ? result : parameters[0], "`main` can't take parameters or return a value")
	}
}

// a procedure used as a value: `proc(int) -> int`
procedure_value_type :: proc(checker: ^Checker, procedure: Node_Id) -> Type {
	tree := checker.tree
	parameters := list_items(tree, tree.nodes[procedure].slots[0])
	types := make([]Type, len(parameters), checker.temporary)
	for parameter, index in parameters do types[index] = tree.types[parameter]
	return procedure_type(tree, types, tree.types[procedure])
}

check_procedure :: proc(checker: ^Checker, procedure: Node_Id) {
	tree := checker.tree
	node := tree.nodes[procedure]
	scope_start := len(checker.symbols)
	defer pop_scope(checker, scope_start)
	checker.procedure, checker.result = procedure, tree.types[procedure]
	checker.loops, checker.breakables = 0, 0
	for parameter in list_items(tree, node.slots[0]) {
		declare(checker, scope_start, tree.nodes[parameter].atom, .Variable, parameter, tree.types[parameter])
	}
	if .Foreign in node.flags do return // its body is in a C library
	body := Node_Id(node.slots[1])
	check_block(checker, body)
	if checker.result != TYPE_NONE && checker.result != TYPE_INVALID && !block_returns(tree, body) {
		type_error(checker, Node_Id(node.slots[2]), "`%s` must return %s on every path", atom_text(tree, node.atom), phrase(checker, checker.result))
	}
}

// whether a block always ends in a return: its last statement is one, an if whose branches both do,
// or a switch with a default whose cases all do
block_returns :: proc(tree: ^Tree, block: Node_Id) -> bool {
	if tree.nodes[block].kind == .ElseIf do return statements_return(tree, {block})
	return statements_return(tree, list_items(tree, tree.nodes[block].slots[0]))
}

statements_return :: proc(tree: ^Tree, statements: []Node_Id) -> bool {
	if len(statements) == 0 do return false
	last := tree.nodes[unwrap(tree, statements[len(statements) - 1])]
	#partial switch last.kind {
	case .Return:
		return true
	case .NoBoundsCheck:
		return block_returns(tree, Node_Id(last.slots[0]))
	case .If, .ElseIf:
		return last.slots[2] != 0 && block_returns(tree, Node_Id(last.slots[1])) && block_returns(tree, Node_Id(last.slots[2]))
	case .Switch, .TypeSwitch:
		has_default := false
		for case_node in list_items(tree, last.slots[1]) {
			if len(list_items(tree, tree.nodes[case_node].slots[0])) == 0 do has_default = true
			if !statements_return(tree, list_items(tree, tree.nodes[case_node].slots[1])) do return false
		}
		return has_default
	}
	return false
}

// ---- statements ----

check_block :: proc(checker: ^Checker, block: Node_Id) {
	if checker.tree.nodes[block].kind == .ElseIf do check_statements(checker, {block}) // an `else if` is the one statement of the else
	else do check_statements(checker, list_items(checker.tree, checker.tree.nodes[block].slots[0]))
}

// a scope of its own for the statements of a block or a `case`; `binding` is a name that's declared first
check_statements :: proc(checker: ^Checker, statements: []Node_Id, binding := Atom(0), binding_type := TYPE_INVALID, binding_node := Node_Id(0)) {
	scope_start := len(checker.symbols)
	defer pop_scope(checker, scope_start)
	if binding != 0 do declare(checker, scope_start, binding, .Variable, binding_node, binding_type)
	for statement in statements do check_statement(checker, scope_start, statement)
}

check_statement :: proc(checker: ^Checker, scope_start: int, statement: Node_Id) {
	tree := checker.tree
	node := tree.nodes[statement]
	first, second := Node_Id(node.slots[0]), Node_Id(node.slots[1])
	checker.or_return_allowed = 0
	#partial switch node.kind {
	case .VariableDeclaration, .ExpressionStatement: if tree.nodes[first].kind == .OrReturn do checker.or_return_allowed = first
	case .TypedVariable, .Assignment, .MultiVariable, .MultiAssignment: if second != 0 && tree.nodes[second].kind == .OrReturn do checker.or_return_allowed = second
	}
	#partial switch node.kind {
	case .Directive:
		check_directive(checker, statement)
		if second != 0 do check_statement(checker, scope_start, second)
	case .VariableDeclaration, .TypedVariable:
		check_variable(checker, scope_start, statement)
	case .MultiVariable:
		check_multi_variable(checker, scope_start, statement)
	case .MultiAssignment:
		check_multi_assignment(checker, statement)
	case .NoBoundsCheck:
		check_block(checker, first)
	case .Assignment:
		check_assignment(checker, statement)
	case .AddAssignment, .SubtractAssignment, .MultiplyAssignment, .DivideAssignment:
		check_compound_assignment(checker, statement)
	case .If, .ElseIf:
		expect_bool(checker, first, "an `if` condition")
		check_block(checker, second)
		if node.slots[2] != 0 do check_block(checker, Node_Id(node.slots[2]))
	case .While:
		expect_bool(checker, first, "a `while` condition")
		check_loop_body(checker, second)
	case .ForRange, .ForRangeInclusive:
		check_range_loop(checker, statement)
	case .ForEach:
		check_each_loop(checker, statement)
	case .ForEachPair:
		check_pair_loop(checker, statement)
	case .Switch:
		check_switch(checker, statement)
	case .TypeSwitch:
		check_type_switch(checker, statement)
	case .Break:
		if checker.breakables == 0 do type_error(checker, statement, "`break` needs a loop or a `switch` around it")
	case .Continue:
		if checker.loops == 0 do type_error(checker, statement, "`continue` needs a loop around it")
	case .Defer:
		#partial switch tree.nodes[first].kind {
		case .Assignment, .AddAssignment, .SubtractAssignment, .MultiplyAssignment, .DivideAssignment, .ExpressionStatement, .Unparsed:
			check_statement(checker, scope_start, first)
		case:
			type_error(checker, first, "`defer` takes a call or an assignment")
		}
	case .Return:
		check_return(checker, statement)
	case .ExpressionStatement:
		check_expression(checker, first)
		// a value nobody uses: C would warn about it, and it is nearly always a typing mistake
		if (tree.nodes[first].kind != .FunctionCall && tree.nodes[first].kind != .OrReturn) || (int(first) < len(tree.calls) && tree.calls[first].kind == .Conversion) {
			type_error(checker, first, "this value is not used: a statement is a call, an assignment or a control statement")
		}
	}
}

check_loop_body :: proc(checker: ^Checker, body: Node_Id) {
	checker.loops += 1
	checker.breakables += 1
	check_block(checker, body)
	checker.loops -= 1
	checker.breakables -= 1
}

// `for i in 0..<n`: both ends are the same integer type, and `i` has it
check_range_loop :: proc(checker: ^Checker, loop: Node_Id) {
	tree := checker.tree
	node := tree.nodes[loop]
	from, to := Node_Id(node.slots[0]), Node_Id(node.slots[1])
	type, end_type := check_operands(checker, from, to, TYPE_INVALID)
	if !compatible(type, end_type) {
		type_error(checker, to, "a range needs two integers of the same type, got %s and %s", phrase(checker, type), phrase(checker, end_type))
	} else if !is_integer(underlying_kind(tree, type)) && type != TYPE_INVALID {
		type_error(checker, from, "a range goes over integers, not %s", phrase(checker, type))
		type = TYPE_INVALID
	}
	tree.types[loop] = type
	scope_start := len(checker.symbols)
	defer pop_scope(checker, scope_start)
	declare(checker, scope_start, node.atom, .Variable, loop, type)
	check_loop_body(checker, Node_Id(node.slots[2]))
}

// `for x in array`: x is a copy of each element
check_each_loop :: proc(checker: ^Checker, loop: Node_Id) {
	tree := checker.tree
	node := tree.nodes[loop]
	collection := check_value(checker, Node_Id(node.slots[0]))
	element := TYPE_INVALID
	#partial switch underlying_kind(tree, collection) {
	case .Array, .Slice, .Dynamic_Array:
		element = type_element(tree, underlying(tree, collection))
	case .String:
		element = Type(Type_Kind.U8)
	case .Soa_Array:
		type_error(checker, Node_Id(node.slots[0]), "an `#soa` array is looped over by index: `for i in 0..<len(points)`")
	case .Invalid:
	case:
		type_error(checker, Node_Id(node.slots[0]), "can't loop over %s: use an array, a slice, a dynamic array or a range", phrase(checker, collection))
	}
	tree.types[loop] = element
	scope_start := len(checker.symbols)
	defer pop_scope(checker, scope_start)
	declare(checker, scope_start, node.atom, .Variable, loop, element)
	check_loop_body(checker, Node_Id(node.slots[1]))
}

// `for value, index in xs` and `for key, value in map`
check_pair_loop :: proc(checker: ^Checker, loop: Node_Id) {
	tree := checker.tree
	node := tree.nodes[loop]
	names := list_items(tree, node.slots[0])
	collection := check_value(checker, Node_Id(node.slots[1]))
	types := [2]Type{TYPE_INVALID, TYPE_INVALID}
	#partial switch underlying_kind(tree, collection) {
	case .Array, .Slice, .Dynamic_Array:
		types = {type_element(tree, underlying(tree, collection)), TYPE_I32}
	case .String:
		types = {Type(Type_Kind.U8), TYPE_I32}
	case .Map:
		entry := tree.type_entries[underlying(tree, collection)]
		types = {Type(entry.count), entry.element}
	case .Invalid:
	case:
		type_error(checker, Node_Id(node.slots[1]), "can't loop over %s with two names: use an array, a slice, a dynamic array or a map", phrase(checker, collection))
	}
	if len(names) != 2 do type_error(checker, loop, "a loop with several names has two: `for value, index in items` or `for key, value in map`")
	scope_start := len(checker.symbols)
	defer pop_scope(checker, scope_start)
	for name, index in names {
		if index > 1 do break
		tree.types[name] = types[index]
		if text := atom_text(tree, tree.nodes[name].atom); text != "_" do declare(checker, scope_start, tree.nodes[name].atom, .Variable, name, types[index])
	}
	check_loop_body(checker, Node_Id(node.slots[2]))
}

check_switch :: proc(checker: ^Checker, statement: Node_Id) {
	tree := checker.tree
	node := tree.nodes[statement]
	subject := check_value(checker, Node_Id(node.slots[0]))
	kind := underlying_kind(tree, subject)
	if !is_integer(kind) && kind != .Enum && kind != .Bool && kind != .Invalid {
		type_error(checker, Node_Id(node.slots[0]), "a `switch` goes over an integer, a bool or an enum, not %s", phrase(checker, subject))
	}
	checker.breakables += 1
	defer checker.breakables -= 1
	for case_node in list_items(tree, node.slots[1]) {
		for value in list_items(tree, tree.nodes[case_node].slots[0]) {
			have := check_value(checker, value, subject)
			if !assignable(checker, subject, value, have) {
				type_error(checker, value, "this `case` is %s, but the `switch` is on %s", phrase(checker, have), phrase(checker, subject))
			} else if !is_constant(checker, value) {
				type_error(checker, value, "a `case` value must be a constant")
			}
		}
		check_statements(checker, list_items(tree, tree.nodes[case_node].slots[1]))
	}
}

// `switch shape in union_value`: each case names a variant, and `shape` has that type inside it
check_type_switch :: proc(checker: ^Checker, statement: Node_Id) {
	tree := checker.tree
	node := tree.nodes[statement]
	subject := check_value(checker, Node_Id(node.slots[0]))
	if type_kind(tree, subject) != .Union && subject != TYPE_INVALID {
		type_error(checker, Node_Id(node.slots[0]), "this `switch` goes over the variants of a union, not %s", phrase(checker, subject))
		subject = TYPE_INVALID
	}
	checker.breakables += 1
	defer checker.breakables -= 1
	for case_node in list_items(tree, node.slots[1]) {
		values := list_items(tree, tree.nodes[case_node].slots[0])
		binding := subject
		for value in values {
			variant := resolve_type_argument(checker, value)
			if subject != TYPE_INVALID && variant != TYPE_INVALID && variant != TYPE_NIL && variant_tag(tree, subject, variant) == 0 {
				type_error(checker, value, "%s is not one of the variants of `%s`", phrase(checker, variant), type_name(tree, subject))
			}
			if len(values) == 1 && variant != TYPE_NIL do binding = variant
		}
		tree.types[case_node] = binding
		check_statements(checker, list_items(tree, tree.nodes[case_node].slots[1]), node.atom, binding, case_node)
	}
}

// a place something can be stored in: a variable, an element, a field, what a pointer points to
is_place :: proc(checker: ^Checker, expression: Node_Id) -> bool {
	tree := checker.tree
	node := tree.nodes[expression]
	#partial switch node.kind {
	case .Identifier:
		symbol, found := lookup(checker, node.atom)
		return found && symbol.kind == .Variable
	case .Dereference:
		return true
	case .Index:
		base := Node_Id(node.slots[0])
		kind := underlying_kind(tree, tree.types[base])
		return (kind != .Array && kind != .Map) || is_place(checker, base) // a map is written through its variable
	case .Selector:
		base := Node_Id(node.slots[0])
		if tree.nodes[base].kind == .Index && underlying_kind(tree, tree.types[Node_Id(tree.nodes[base].slots[0])]) == .Map do return false // a map's value is replaced whole
		return underlying_kind(tree, tree.types[base]) == .Pointer || is_place(checker, base)
	}
	return false
}

// the type of what's assigned to
check_target :: proc(checker: ^Checker, target: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[target]
	if node.kind == .Identifier {
		name := atom_text(tree, node.atom)
		symbol, found := lookup(checker, node.atom)
		switch {
		case !found:
			undefined_name(checker, target, name)
		case symbol.kind == .Constant:
			type_error(checker, target, "`%s` is a constant, it can't be assigned to", name)
		case symbol.kind != .Variable:
			kinds := [Symbol_Kind]string{.Package = "package", .Procedure = "procedure", .Variable = "variable", .Constant = "constant", .Type_Name = "type"}
			type_error(checker, target, "`%s` is a %s, only a variable can be assigned to", name, kinds[symbol.kind])
		case:
			tree.types[target] = symbol.type
			return symbol.type
		}
		return TYPE_INVALID
	}
	type := check_expression(checker, target)
	if type != TYPE_INVALID && !is_place(checker, target) {
		type_error(checker, target, "only a variable, an element or a field can be assigned to")
		return TYPE_INVALID
	}
	return type
}

check_assignment :: proc(checker: ^Checker, statement: Node_Id) {
	tree := checker.tree
	node := tree.nodes[statement]
	target, value := Node_Id(node.slots[0]), Node_Id(node.slots[1])
	want := check_target(checker, target)
	have := check_value(checker, value, want)
	if !assignable(checker, want, value, have) {
		mismatch(checker, value, want, have, "%s is %s", describe_place(checker, target), phrase(checker, want))
	}
}

// "`x`" for a variable, "this" for anything else
describe_place :: proc(checker: ^Checker, target: Node_Id) -> string {
	name := callee_name(checker.tree, target)
	return name == "this" ? "it" : strings.concatenate({"`", name, "`"}, context.temp_allocator)
}

// `x += 1`: the same as `x = x + 1`
check_compound_assignment :: proc(checker: ^Checker, statement: Node_Id) {
	tree := checker.tree
	node := tree.nodes[statement]
	target, value := Node_Id(node.slots[0]), Node_Id(node.slots[1])
	want := check_target(checker, target)
	have := check_value(checker, value, want)
	operation := COMPOUND_OPERATORS[node.kind]
	arithmetic_type(checker, statement, operation, want, have)
}

COMPOUND_OPERATORS := #partial [Node_Kind]Node_Kind {
	.AddAssignment      = .Add,
	.SubtractAssignment = .Subtract,
	.MultiplyAssignment = .Multiply,
	.DivideAssignment   = .Divide,
}

check_return :: proc(checker: ^Checker, statement: Node_Id) {
	tree := checker.tree
	value := Node_Id(tree.nodes[statement].slots[0])
	name := atom_text(tree, tree.nodes[checker.procedure].atom)
	switch {
	case value != 0 && tree.nodes[value].kind == .Tuple:
		check_returned_values(checker, statement, value, name)
	case value != 0 && checker.result == TYPE_NONE:
		check_value(checker, value)
		diagnostic := type_error(checker, value, "`%s` doesn't return a value", name)
		diagnostic.label = "unexpected value"
		diagnostic.help = note(checker, "give `%s` a result type, like `-> int`, or return nothing", name)
	case value != 0:
		if have := check_value(checker, value, checker.result); !assignable(checker, checker.result, value, have) {
			mismatch(checker, value, checker.result, have, "`%s` returns %s", name, phrase(checker, checker.result))
		}
	case checker.result != TYPE_NONE && checker.result != TYPE_INVALID:
		type_error(checker, statement, "`%s` must return %s", name, phrase(checker, checker.result)).label = note(checker, "returns nothing, expected %s", phrase(checker, checker.result))
	}
}

// `return a, b`: one value for each result of the procedure
check_returned_values :: proc(checker: ^Checker, statement, value: Node_Id, name: string) {
	tree := checker.tree
	values := make([dynamic]Node_Id, checker.temporary)
	append(&values, Node_Id(tree.nodes[value].slots[0]), Node_Id(tree.nodes[value].slots[1]))
	append(&values, ..list_items(tree, tree.nodes[value].slots[2]))
	if type_kind(tree, checker.result) != .Tuple {
		for each in values do check_value(checker, each)
		if checker.result != TYPE_INVALID {
			type_error(checker, value, "`%s` returns %s, not %d values", name, phrase(checker, checker.result), len(values)).help = note(checker, "give `%s` a result like `-> (int, bool)`", name)
		}
		return
	}
	wanted := procedure_parameters(tree, checker.result)
	if len(wanted) != len(values) {
		for each in values do check_value(checker, each)
		type_error(checker, value, "`%s` returns %d values, this gives %d", name, len(wanted), len(values))
		return
	}
	for each, index in values {
		have := check_value(checker, each, wanted[index])
		if !assignable(checker, wanted[index], each, have) {
			mismatch(checker, each, wanted[index], have, "result %d of `%s` is %s", index + 1, name, phrase(checker, wanted[index]))
		}
	}
	tree.types[value] = checker.result
}

// the value of `a, b := f()` or `a, b = f()`: a call that gives as many values as there are names
check_tuple_source :: proc(checker: ^Checker, value: Node_Id, count: int) -> []Type {
	tree := checker.tree
	have := check_value(checker, value)
	if have == TYPE_INVALID do return nil
	// `v, ok := scores["ann"]`: a map lookup says whether the key was there
	if tree.nodes[value].kind == .Index && count == 2 && underlying_kind(tree, tree.types[Node_Id(tree.nodes[value].slots[0])]) == .Map {
		have = tuple_type(tree, []Type{have, TYPE_BOOL})
		tree.types[value] = have
	}
	if type_kind(tree, have) != .Tuple {
		type_error(checker, value, "this gives %s, and %d names are waiting for values", phrase(checker, have), count)
		return nil
	}
	members := procedure_parameters(tree, have)
	if len(members) != count {
		type_error(checker, value, "this gives %d values, and there are %d names for them", len(members), count)
		return nil
	}
	return members
}

// `a, b := f()`; a name that is `_` takes its value and drops it
check_multi_variable :: proc(checker: ^Checker, scope_start: int, statement: Node_Id) {
	tree := checker.tree
	names := list_items(tree, tree.nodes[statement].slots[0])
	members := check_tuple_source(checker, Node_Id(tree.nodes[statement].slots[1]), len(names))
	for name, index in names {
		type := members != nil ? members[index] : TYPE_INVALID
		tree.types[name] = type
		text := atom_text(tree, tree.nodes[name].atom)
		if text != "_" do declare(checker, scope_start, tree.nodes[name].atom, .Variable, name, type)
	}
}

// `a, b = f()`: each place takes its value
check_multi_assignment :: proc(checker: ^Checker, statement: Node_Id) {
	tree := checker.tree
	targets := list_items(tree, tree.nodes[statement].slots[0])
	members := check_tuple_source(checker, Node_Id(tree.nodes[statement].slots[1]), len(targets))
	for target, index in targets {
		if tree.nodes[target].kind == .Identifier && atom_text(tree, tree.nodes[target].atom) == "_" {
			tree.types[target] = members != nil ? members[index] : TYPE_INVALID
			continue
		}
		want := check_target(checker, target)
		if members != nil && !compatible(want, members[index]) {
			mismatch(checker, target, want, members[index], "%s is %s", describe_place(checker, target), phrase(checker, want))
		}
	}
}

expect_bool :: proc(checker: ^Checker, condition: Node_Id, what: string) {
	if type := check_value(checker, condition); !compatible(TYPE_BOOL, type) {
		mismatch(checker, condition, TYPE_BOOL, type, "%s must be a `bool`", what)
	}
}

// an invalid type was already reported: accepting it everywhere keeps one mistake to one error
compatible :: proc(want, have: Type) -> bool {
	return want == have || want == TYPE_INVALID || have == TYPE_INVALID
}

// Whether a value of type `have` can be stored where `want` is expected. Besides the same type, `nil` goes
// in pointers, procedures and unions, and a union takes any of its variants: that conversion is recorded
// on the expression for the backend (tree.targets)
assignable :: proc(checker: ^Checker, want: Type, expression: Node_Id, have: Type) -> bool {
	tree := checker.tree
	if compatible(want, have) do return true
	// a handle: `#foreign("vulkan.h") Instance :: distinct rawptr` takes nil like the pointer under it
	if type_kind(tree, want) == .Distinct && have == TYPE_NIL {
		#partial switch underlying_kind(tree, want) {
		case .Pointer, .RawPtr, .CString: return true
		}
	}
	#partial switch type_kind(tree, want) {
	case .Pointer, .Procedure, .CString:
		return have == TYPE_NIL
	case .RawPtr: // any pointer, the way C converts to `void *`
		return have == TYPE_NIL || type_kind(tree, have) == .Pointer || type_kind(tree, have) == .CString
	case .Slice, .Dynamic_Array: // nil is the empty one
		if have == TYPE_NIL {
			tree.targets[expression] = want
			return true
		}
	case .Union:
		if have == TYPE_NIL || variant_tag(tree, want, have) != 0 {
			tree.targets[expression] = want
			return true
		}
	}
	return false
}
