// Directives: the one way to extend the language with annotations and compile-time checks.
// `#assert(LENGTH > 0)` stands alone; `#name(args) declaration` is attached to what follows.
// Both are the same node (Node_Kind.Directive: name, arguments, optional target), so every
// syntax, the printer and the checker have one path for them. A new directive is one row in
// DIRECTIVES, plus the procedure that checks it: no new node kind, no syntax change.
package lang

Directive_Info :: struct {
	name:        string,
	// what it may be attached to; empty means it stands alone and takes no target
	applies:     bit_set[Node_Kind],
	least, most: i32, // argument count; most = -1 for any
	check:       proc(checker: ^Checker, directive: Node_Id),
}

DIRECTIVES := [?]Directive_Info {
	{"assert", {}, 1, 2, check_assert},
	{"meta", {.FunctionDeclaration}, 0, 0, check_meta},
	{"generated", DECLARATION, 1, 1, check_generated},
	{"macro", {.FunctionDeclaration}, 0, 0, check_macro},
	{"foreign", {.FunctionDeclaration, .StructDeclaration, .ConstantDeclaration, .DistinctDeclaration}, 1, 2, check_foreign},
	{"c_vararg", {.FunctionDeclaration}, 0, 0, check_c_vararg},
	{"test", {.FunctionDeclaration}, 0, 0, check_test},
	{"link", {}, 1, -1, check_link},
	{"view", DECLARATION, 1, 2, check_view},
}

// the arguments of the directive `name` in front of a declaration, or nil
directive_arguments :: proc(tree: ^Tree, node: Node_Id, name: string) -> []Node_Id {
	for directive := node; directive != 0 && tree.nodes[directive].kind == .Directive; directive = Node_Id(tree.nodes[directive].slots[1]) {
		if atom_text(tree, tree.nodes[directive].atom) == name do return list_items(tree, tree.nodes[directive].slots[0])
	}
	return nil
}

// whether a declaration or statement has `#name` in front of it
has_directive :: proc(tree: ^Tree, node: Node_Id, name: string) -> bool {
	for directive := node; directive != 0 && tree.nodes[directive].kind == .Directive; directive = Node_Id(tree.nodes[directive].slots[1]) {
		if atom_text(tree, tree.nodes[directive].atom) == name do return true
	}
	return false
}

find_directive :: proc(name: string) -> ^Directive_Info {
	for &info in DIRECTIVES do if info.name == name do return &info
	return nil
}

// Follow directives down to what they're attached to: the declaration or statement itself.
// A directive standing alone is nothing to compile, and gives 0.
unwrap :: proc(tree: ^Tree, node: Node_Id) -> Node_Id {
	node := node
	for node != 0 && tree.nodes[node].kind == .Directive do node = Node_Id(tree.nodes[node].slots[1])
	return node
}

// the items of a list with directives removed, so passes that look for declarations or statements
// by kind never see a wrapper. Items marked with the directive `without` are left out altogether
// (a backend leaves out `#meta` procedures: they ran at build time and aren't part of the program)
list_unwrapped :: proc(tree: ^Tree, list: u32, allocator := context.allocator, without := "") -> []Node_Id {
	items := list_items(tree, list)
	result := make([dynamic]Node_Id, 0, len(items), allocator)
	for item in items {
		if without != "" && has_directive(tree, item, without) do continue
		if target := unwrap(tree, item); target != 0 do append(&result, target)
	}
	return result[:]
}

// every directive in a list, outermost first, for the checker to run
check_directives :: proc(checker: ^Checker, list: u32) {
	for item in list_items(checker.tree, list) do check_directive(checker, item)
}

check_directive :: proc(checker: ^Checker, node: Node_Id) {
	tree := checker.tree
	for directive := node; directive != 0 && tree.nodes[directive].kind == .Directive; directive = Node_Id(tree.nodes[directive].slots[1]) {
		name := atom_text(tree, tree.nodes[directive].atom)
		info := find_directive(name)
		if info == nil {
			// not one of ours: kept as data when a plugin registered its name, an error otherwise
			if key, is_key := find_annotation_key(name); is_key do check_annotation_directive(checker, directive, key)
			else do report(checker, .Unknown_Directive, directive, name)
			continue
		}
		arguments := list_items(tree, tree.nodes[directive].slots[0])
		if len(arguments) < int(info.least) || (info.most >= 0 && len(arguments) > int(info.most)) {
			argument_count_error(checker, directive, name, int(info.least), int(info.most), len(arguments))
			continue
		}
		if target := Node_Id(tree.nodes[directive].slots[1]); target != 0 {
			if tree.nodes[unwrap(tree, target)].kind not_in info.applies && info.applies != {} {
				type_error(checker, directive, "`#%s` can't be put on this", name)
			} else if info.applies == {} do type_error(checker, directive, "`#%s` stands alone, it doesn't take a declaration", name)
		} else if info.applies != {} {
			type_error(checker, directive, "`#%s` goes in front of a declaration", name)
		}
		info.check(checker, directive)
	}
}

// `#assert(condition, "message")`: the condition is known when the program is compiled, and must hold
check_assert :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	arguments := list_items(tree, tree.nodes[directive].slots[0])
	expect_bool(checker, arguments[0], "an `#assert` condition")
	if len(arguments) == 2 && tree.nodes[arguments[1]].kind != .StringLiteral {
		type_error(checker, arguments[1], "the message of `#assert` is a string")
	}
	value, known := constant_integer(checker, arguments[0])
	switch {
	case !known:
		type_error(checker, arguments[0], "`#assert` needs a condition that is known at compile time")
	case value == 0:
		message := len(arguments) == 2 && tree.nodes[arguments[1]].kind == .StringLiteral ? atom_text(tree, tree.nodes[arguments[1]].atom) : "assertion failed"
		type_error(checker, directive, "%s", message)
	}
}

// `#meta name :: proc()`: run when the program is built (package meta); what it prints is
// more declarations. It takes nothing and gives nothing back
check_meta :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	procedure := unwrap(tree, directive)
	node := tree.nodes[procedure]
	if node.slots[0] != 0 || node.slots[2] != 0 {
		type_error(checker, directive, "a `#meta` procedure takes no parameters and has no result: it prints declarations")
	}
	if atom_text(tree, node.atom) == "main" do type_error(checker, directive, "`main` can't be a `#meta` procedure")
}

// `#test name :: proc() { expect(x == 1) }`: run by `funC test`, left out of every other build.
// It takes nothing and gives nothing back; `expect` and `expect_equal` record what fails and go on
check_test :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	node := tree.nodes[unwrap(tree, directive)]
	if node.slots[0] != 0 && len(list_items(tree, node.slots[0])) > 0 || node.slots[2] != 0 {
		type_error(checker, directive, "a `#test` procedure takes no parameters and has no result")
	}
}

// `#generated("name") declaration`: put in front of what the metaprogram `name` printed, so the
// expanded program (`funC expand`, the editor's expanded view) shows where each declaration came from.
// It is ordinary source too: pasting generated code into a file freezes it
check_generated :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	argument := list_items(tree, tree.nodes[directive].slots[0])[0]
	if tree.nodes[argument].kind != .StringLiteral do type_error(checker, argument, "`#generated` takes the name of the metaprogram, as a string")
}

// `#view("table", "caption")` is metadata for an editor: how to show the declaration after it (the name of a view, and a caption).
// It changes nothing in the program.
check_view :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	for argument in list_items(tree, tree.nodes[directive].slots[0]) {
		if tree.nodes[argument].kind != .StringLiteral do type_error(checker, argument, "`#view` takes strings: the name of a view, and a caption")
	}
}

// `#macro name :: proc(a: expr) -> expr { ... }`: see macros.odin. Macros are expanded away before
// checking (expand_macros), so this only guards the one thing that would otherwise surface later
check_macro :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	if atom_text(tree, tree.nodes[unwrap(tree, directive)].atom) == "main" do type_error(checker, directive, "`main` can't be a `#macro`")
}

// `#foreign("raylib.h") InitWindow :: proc(width: int, height: int, title: cstring) {}`: the declaration is
// in a C header, which the generated C includes, so nothing is compiled for it. `#foreign("raylib.h", "TextFormat")`
// says the C name when it isn't the name used here. The body is empty (every
// view can write that); a struct lists the fields the program uses, with the names C gives them; a constant
// (a macro or an enum member in the header, like raylib's `RED`) says the type and value funC should assume
check_foreign :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	arguments := list_items(tree, tree.nodes[directive].slots[0])
	if tree.nodes[arguments[0]].kind != .StringLiteral do type_error(checker, arguments[0], "`#foreign` takes the header the declaration is in, as a string")
	if len(arguments) == 2 && tree.nodes[arguments[1]].kind != .StringLiteral do type_error(checker, arguments[1], "the second argument of `#foreign` is the name C gives it, as a string")
	target := unwrap(tree, directive)
	tree.nodes[target].flags += {.Foreign}
	if tree.nodes[target].kind == .FunctionDeclaration && len(list_items(tree, tree.nodes[Node_Id(tree.nodes[target].slots[1])].slots[0])) > 0 {
		type_error(checker, directive, "a `#foreign` procedure has no body: leave it empty")
	}
}

// `#foreign("stdio.h") #c_vararg printf :: proc(format: cstring) -> i32 {}`: a call may give more arguments than
// the declaration names, which C takes as it takes the `...` of a prototype (check_c_vararg_arguments)
check_c_vararg :: proc(checker: ^Checker, directive: Node_Id) {
	tree := checker.tree
	target := unwrap(tree, directive)
	// `#foreign` may be written before or after this one: before, it has marked the declaration already
	if !has_directive(tree, directive, "foreign") && .Foreign not_in tree.nodes[target].flags {
		type_error(checker, directive, "`#c_vararg` goes with `#foreign`: only a C function can take the extra arguments")
	}
	tree.nodes[target].flags += {.C_Vararg}
}

// `#link("raylib", "opengl32")`: libraries the program needs. `funC build` passes them to the C compiler
check_link :: proc(checker: ^Checker, directive: Node_Id) {
	for argument in list_items(checker.tree, checker.tree.nodes[directive].slots[0]) {
		if checker.tree.nodes[argument].kind != .StringLiteral do type_error(checker, argument, "`#link` takes library names, as strings")
	}
}
