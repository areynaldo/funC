// Macros, in the language itself: a `#macro` is an ordinary procedure, and a call to it is replaced
// by its body with the arguments put in. No second syntax, no strings of code, nothing to learn
// beyond one directive (the way Nim's templates and Jai's macros read).
//
//     #macro twice :: proc(x: expr) -> expr {
//         return x + x
//     }
//
//     #macro swap :: proc(a: expr, b: expr) {
//         t := a
//         a = b
//         b = t
//     }
//
//     main :: proc() {
//         n := twice(3)       // 3 + 3
//         swap(p, q)          // the three lines, with `t` renamed
//     }
//
// - A macro whose body is a single `return value` is an *expression* macro: the call becomes that value.
//   Any other body is a *statement* macro: the call, standing alone as a statement, becomes the statements.
// - An argument is a piece of the tree, not a value: it is put in wherever the parameter is used (and
//   worked out each time), so `twice(next())` calls `next` twice. Parameter types are only for the reader.
// - Hygiene, the way Jai does it: a macro sees the scope it is *defined* in, not the one it is called from.
//   A variable the macro declares gets a fresh name at every expansion, so it can't capture or shadow the
//   caller's. A name it uses but doesn't declare must be one of the file's own (a procedure, a constant, a
//   type, an import, a builtin): anything else is an error where the macro is written. And such a name can't
//   be hidden by a variable of the caller's: that is an error at the call, not a silent capture.
// - The way into the caller's scope is explicit: `game, with a backtick, is the caller's `game`, looked up
//   where the macro is used. `#macro die_if :: proc(condition: expr) { if condition { die(`game); return } }`
// - Expansion happens on the tree, before checking: `expand_macros` returns a new file, and the file as
//   written (what every view prints) is untouched. The macros are not part of the result.
package lang

import "core:fmt"
import "core:slice"
import "core:strings"

MAX_MACRO_DEPTH :: 32

@(private = "file")
Expander :: struct {
	tree:        ^Tree,
	macros:      map[string]Node_Id, // name -> the procedure
	diagnostics: ^[dynamic]Diagnostic,
	counter:     int, // expansions so far, for fresh names
	depth:       int,
	at:          Node_Id, // the call being expanded: where the expanded nodes say they are
	globals:     map[string]bool, // what a macro body may name without a backtick: the file's own names
	locals:      [dynamic]Atom, // the variables in scope at the place being rewritten
	used:        map[Node_Id][]string, // per macro: the global names its body uses
}

// the file with every call of a `#macro` expanded and the macros themselves left out;
// `root` itself when the file has no macros
expand_macros :: proc(tree: ^Tree, root: Node_Id, diagnostics: ^[dynamic]Diagnostic) -> Node_Id {
	zone(.Expand_Macros)
	if root == 0 do return root
	scratch := scratch_begin()
	defer scratch_end(scratch)
	expander := Expander {
		tree        = tree,
		macros      = make(map[string]Node_Id, scratch.allocator),
		diagnostics = diagnostics,
		globals     = make(map[string]bool, scratch.allocator),
		locals      = make([dynamic]Atom, scratch.allocator),
		used        = make(map[Node_Id][]string, scratch.allocator),
	}
	items := list_items(tree, tree.nodes[root].slots[0])
	kept := make([dynamic]Node_Id, 0, len(items), scratch.allocator)
	for item in items {
		declaration := unwrap(tree, item)
		if declaration == 0 do continue
		if tree.nodes[declaration].kind == .Import {
			// `import "core:fmt"` makes `fmt`
			path := atom_text(tree, tree.nodes[declaration].atom)
			if cut := strings.last_index_any(path, ":/"); cut >= 0 do path = path[cut + 1:]
			expander.globals[path] = true
		} else if tree.nodes[declaration].atom != 0 {
			expander.globals[atom_text(tree, tree.nodes[declaration].atom)] = true
		}
	}
	for item in items {
		if has_directive(tree, item, "macro") {
			macro := unwrap(tree, item)
			expander.macros[atom_text(tree, tree.nodes[macro].atom)] = macro
		} else {
			append(&kept, item)
		}
	}
	if len(expander.macros) == 0 do return root
	for _, macro in expander.macros do check_macro_names(&expander, macro)
	file := tree.nodes[root]
	file.slots[0] = add_list(tree, kept[:])
	file_id := add_node(tree, file)
	return rewrite(&expander, file_id)
}

// the macro a call names, if it names one
@(private = "file")
macro_called :: proc(e: ^Expander, call: Node_Id) -> (macro: Node_Id, ok: bool) {
	if call == 0 || e.tree.nodes[call].kind != .FunctionCall do return 0, false
	callee := Node_Id(e.tree.nodes[call].slots[0])
	if e.tree.nodes[callee].kind != .Identifier do return 0, false
	return e.macros[atom_text(e.tree, e.tree.nodes[callee].atom)]
}

@(private = "file")
macro_error :: proc(e: ^Expander, format: string, args: ..any) {
	macro_error_at(e, e.at, format, ..args)
}

@(private = "file")
macro_error_at :: proc(e: ^Expander, at: Node_Id, format: string, args: ..any) {
	node := e.tree.nodes[at]
	append(e.diagnostics, Diagnostic{code = .Type_Error, start = node.start, end = node.end, detail = fmt.aprintf(format, ..args, allocator = tree_allocator(e.tree))})
}

// whether a name is there for every macro: the file's own, the constants, the builtins, the primitive types
@(private = "file")
is_global :: proc(e: ^Expander, name: string) -> bool {
	if name in e.globals || find_builtin(name) != nil do return true
	for constant in CONSTANTS do if name == constant do return true
	for primitive in PRIMITIVE_NAMES do if primitive != "" && name == primitive do return true
	return false
}

// Where a macro is defined, every name its body uses has to be there: a parameter, something the body
// declares, or one of the file's own names. Anything else is the caller's, and has to say so with a backtick
@(private = "file")
check_macro_names :: proc(e: ^Expander, macro: Node_Id) {
	tree := e.tree
	declared := make(map[Atom]bool, context.temp_allocator)
	declared_names(tree, Node_Id(tree.nodes[macro].slots[1]), &declared)
	for parameter in list_items(tree, tree.nodes[macro].slots[0]) do declared[tree.nodes[parameter].atom] = true
	used := make([dynamic]string, context.temp_allocator)
	walk :: proc(e: ^Expander, macro, node: Node_Id, declared: map[Atom]bool, used: ^[dynamic]string) {
		if node == 0 do return
		n := e.tree.nodes[node]
		if n.kind == .Identifier && !declared[n.atom] {
			name := atom_text(e.tree, n.atom)
			if is_global(e, name) {
				if !slice.contains(used[:], name) do append(used, name)
			} else {
				macro_error_at(e, node, "the macro `%s` uses `%s`, which isn't declared where the macro is: write `%s for the caller's", atom_text(e.tree, e.tree.nodes[macro].atom), name, name)
			}
		}
		for field in FIELDS[n.kind] {
			switch field.kind {
			case .Atom:
			case .Child: walk(e, macro, Node_Id(n.slots[field.slot]), declared, used)
			case .List:  for child in list_items(e.tree, n.slots[field.slot]) do walk(e, macro, child, declared, used)
			}
		}
	}
	walk(e, macro, Node_Id(tree.nodes[macro].slots[1]), declared, &used)
	e.used[macro] = slice.clone(used[:], context.temp_allocator)
}

// a macro can't be called where a variable of the caller's would hide a name the macro uses
@(private = "file")
check_not_hidden :: proc(e: ^Expander, macro: Node_Id) -> bool {
	for name in e.used[macro] {
		for local in e.locals {
			if atom_text(e.tree, local) == name {
				macro_error(e, "the macro `%s` uses `%s`, but a variable named `%s` is in scope here and would hide it", atom_text(e.tree, e.tree.nodes[macro].atom), name, name)
				return false
			}
		}
	}
	return true
}

// A copy of the subtree with its macro calls expanded. Nodes that contain none are shared with the
// original, so a file with a few calls costs a few nodes
@(private = "file")
rewrite :: proc(e: ^Expander, node: Node_Id) -> Node_Id {
	if node == 0 do return 0
	tree := e.tree
	original := tree.nodes[node]
	if macro, ok := macro_called(e, node); ok {
		saved := e.at
		e.at = node
		defer e.at = saved
		replacement, expanded := expand_expression(e, node, macro)
		return expanded ? replacement : node
	}
	// the variables in scope here: a procedure's parameters, a loop's variable, and below, each declaration
	// of a list once it has been passed. They go out of scope with the node that holds them
	scope_mark := len(e.locals)
	defer resize(&e.locals, scope_mark)
	#partial switch original.kind {
	case .FunctionDeclaration:
		for parameter in list_items(tree, original.slots[0]) do append(&e.locals, tree.nodes[parameter].atom)
	case .ForRange, .ForRangeInclusive, .ForEach:
		append(&e.locals, original.atom)
	}
	copy := original
	changed := false
	for field in FIELDS[original.kind] {
		switch field.kind {
		case .Atom:
		case .Child:
			child := Node_Id(original.slots[field.slot])
			if rewritten := rewrite(e, child); rewritten != child {
				copy.slots[field.slot] = u32(rewritten)
				changed = true
			}
		case .List:
			items := list_items(tree, original.slots[field.slot])
			rewritten := make([dynamic]Node_Id, 0, len(items), context.temp_allocator)
			list_changed := false
			for item in items {
				// a statement macro called as a statement becomes the statements, in the list itself
				if statement := unwrap(tree, item); statement != 0 && tree.nodes[statement].kind == .ExpressionStatement {
					call := Node_Id(tree.nodes[statement].slots[0])
					if macro, is_macro := macro_called(e, call); is_macro && !is_expression_macro(tree, macro) {
						saved := e.at
						e.at = call
						expand_statements(e, call, macro, &rewritten)
						e.at = saved
						list_changed = true
						continue
					}
				}
				result := rewrite(e, item)
				if result != item do list_changed = true
				append(&rewritten, result)
				if declaration := unwrap(tree, item); original.kind != .File && declaration != 0 {
					#partial switch tree.nodes[declaration].kind {
					case .VariableDeclaration, .TypedVariable: append(&e.locals, tree.nodes[declaration].atom)
					}
				}
			}
			if list_changed {
				copy.slots[field.slot] = add_list(tree, rewritten[:])
				changed = true
			}
		}
	}
	return changed ? add_node(tree, copy) : node
}

// a body that is `return value` and nothing else
@(private = "file")
is_expression_macro :: proc(tree: ^Tree, macro: Node_Id) -> bool {
	statements := list_items(tree, tree.nodes[Node_Id(tree.nodes[macro].slots[1])].slots[0])
	return len(statements) == 1 && tree.nodes[statements[0]].kind == .Return && tree.nodes[statements[0]].slots[0] != 0
}

// what a call's arguments are, checked against the macro's parameters: the expanded arguments
@(private = "file")
macro_arguments :: proc(e: ^Expander, call, macro: Node_Id) -> (arguments: []Node_Id, ok: bool) {
	tree := e.tree
	parameters := list_items(tree, tree.nodes[macro].slots[0])
	given := list_items(tree, tree.nodes[call].slots[1])
	if len(parameters) != len(given) {
		macro_error(e, "the macro `%s` takes %d argument%s, found %d", atom_text(tree, tree.nodes[macro].atom), len(parameters), len(parameters) == 1 ? "" : "s", len(given))
		return nil, false
	}
	if e.depth >= MAX_MACRO_DEPTH {
		macro_error(e, "the macro `%s` expands into itself without end", atom_text(tree, tree.nodes[macro].atom))
		return nil, false
	}
	// arguments may contain macro calls of their own
	arguments = make([]Node_Id, len(given), context.temp_allocator)
	for argument, index in given do arguments[index] = rewrite(e, argument)
	return arguments, true
}

// a call used as a value
@(private = "file")
expand_expression :: proc(e: ^Expander, call, macro: Node_Id) -> (replacement: Node_Id, ok: bool) {
	if !is_expression_macro(e.tree, macro) {
		macro_error(e, "the macro `%s` doesn't give a value: it has statements, so it is called on a line of its own", atom_text(e.tree, e.tree.nodes[macro].atom))
		return 0, false
	}
	arguments := macro_arguments(e, call, macro) or_return
	if !check_not_hidden(e, macro) do return 0, false
	statements := list_items(e.tree, e.tree.nodes[Node_Id(e.tree.nodes[macro].slots[1])].slots[0])
	e.counter += 1
	return instantiate(e, macro, arguments, Node_Id(e.tree.nodes[statements[0]].slots[0]), e.counter), true
}

// a call standing alone on a line: the macro's statements, appended to `into`.
// A call that can't be expanded stays as it was, so the mistake is reported once
@(private = "file")
expand_statements :: proc(e: ^Expander, call, macro: Node_Id, into: ^[dynamic]Node_Id) {
	arguments, ok := macro_arguments(e, call, macro)
	if ok do ok = check_not_hidden(e, macro)
	if !ok {
		append(into, add_node(e.tree, Node{kind = .ExpressionStatement, slots = {u32(call), 0, 0}, start = e.tree.nodes[call].start, end = e.tree.nodes[call].end}))
		return
	}
	e.counter += 1 // one expansion: all its statements agree on the fresh names
	serial := e.counter
	for statement in list_items(e.tree, e.tree.nodes[Node_Id(e.tree.nodes[macro].slots[1])].slots[0]) {
		append(into, instantiate(e, macro, arguments, statement, serial))
	}
}

// the names a macro body declares: what must be fresh at each expansion
@(private = "file")
declared_names :: proc(tree: ^Tree, node: Node_Id, names: ^map[Atom]bool) {
	if node == 0 do return
	n := tree.nodes[node]
	#partial switch n.kind {
	case .VariableDeclaration, .TypedVariable, .ForRange, .ForRangeInclusive, .ForEach: names[n.atom] = true
	}
	for field in FIELDS[n.kind] {
		switch field.kind {
		case .Atom:
		case .Child: declared_names(tree, Node_Id(n.slots[field.slot]), names)
		case .List:  for child in list_items(tree, n.slots[field.slot]) do declared_names(tree, child, names)
		}
	}
}

// A copy of one statement or value of a macro's body, for one expansion: parameters are the arguments,
// declared names are fresh, and every node says it is at the call. Nested macro calls are then expanded
@(private = "file")
instantiate :: proc(e: ^Expander, macro: Node_Id, arguments: []Node_Id, body: Node_Id, serial: int) -> Node_Id {
	tree := e.tree
	substitution := make(map[Atom]Node_Id, context.temp_allocator)
	for parameter, index in list_items(tree, tree.nodes[macro].slots[0]) do substitution[tree.nodes[parameter].atom] = arguments[index]
	fresh := make(map[Atom]Atom, context.temp_allocator)
	names := make(map[Atom]bool, context.temp_allocator)
	declared_names(tree, Node_Id(tree.nodes[macro].slots[1]), &names)
	for name in names do fresh[name] = intern(&tree.atoms, fmt.tprintf("%s__%d", atom_text(tree, name), serial))

	copy_node :: proc(e: ^Expander, node: Node_Id, substitution: map[Atom]Node_Id, fresh: map[Atom]Atom) -> Node_Id {
		if node == 0 do return 0
		tree := e.tree
		n := tree.nodes[node]
		// `name is the caller's: a plain name there, looked up where the macro is used, never renamed
		if n.kind == .CallerName {
			caller := n
			caller.kind = .Identifier
			caller.start, caller.end = tree.nodes[e.at].start, tree.nodes[e.at].end
			return add_node(tree, caller)
		}
		if n.kind == .Identifier {
			if argument, is_parameter := substitution[n.atom]; is_parameter do return argument
		}
		copy := n
		copy.start, copy.end = tree.nodes[e.at].start, tree.nodes[e.at].end
		if renamed, is_fresh := fresh[n.atom]; is_fresh {
			#partial switch n.kind {
			case .Identifier, .VariableDeclaration, .TypedVariable, .ForRange, .ForRangeInclusive, .ForEach: copy.atom = renamed
			}
		}
		for field in FIELDS[n.kind] {
			switch field.kind {
			case .Atom:
			case .Child: copy.slots[field.slot] = u32(copy_node(e, Node_Id(n.slots[field.slot]), substitution, fresh))
			case .List:
				items := list_items(tree, n.slots[field.slot])
				copies := make([]Node_Id, len(items), context.temp_allocator)
				for item, index in items do copies[index] = copy_node(e, item, substitution, fresh)
				copy.slots[field.slot] = add_list(tree, copies)
			}
		}
		return add_node(tree, copy)
	}
	instance := copy_node(e, body, substitution, fresh)
	e.depth += 1
	defer e.depth -= 1
	return rewrite(e, instance)
}
