// Generic procedures and generic types, by instantiation. A procedure `max :: proc(a: $T, b: T) -> T` is checked
// once per set of types its calls bind; a struct or union `Pair :: struct($A: typeid, $B: typeid) {...}` once per
// set of arguments its uses give (`Pair(i32, f32)`). An instance is a copy of the declaration checked with its
// parameters bound, kept in tree.instances next to the file's declarations rather than in them, and a backend
// emits each one under a name of its own.
//
// The design follows Odin's checker (check_type.cpp), which is worth reading beside this file:
//   - Types are interned, so "the same instance" is plain equality of ids and bindings: no structural type
//     comparison. `Pair(i32, f32)` written in two places is one type.
//   - An instance keeps a link to its template (`Instance.generic`, Odin's `polymorphic_parent`). To match a
//     parameter `p: Pair($A, $B)` against a value, compare parents and then unify the arguments pairwise: no
//     special rule for "a Pair of anything".
//   - An instance is entered in the table *before* its fields are resolved, so a field `next: ^Node(T)` inside
//     `Node(T)` finds the instance being built instead of building another one without end.
//   - A template is never given a type of its own, and an instance that still has an unbound `$T` is never entered
//     in the table (Odin: "do not add polymorphic specializations to gen_types").
//   - An instance is named the way its use is written, `Pair(i32, f32)`, so errors read like the source.
//   - A parameter is a type or a constant (Odin's PolyBind_Type and PolyBind_Value): `Buffer :: struct($N: int)`
//     binds `N` as a constant that array lengths can use.
package lang

import "core:fmt"
import "core:strings"

// what the parameters of a generic procedure or type are bound to so far, in the order they were met
Bindings :: struct {
	names:       [MAX_TYPE_PARAMETERS]Atom,
	types:       [MAX_TYPE_PARAMETERS]Type, // a type parameter's type; for a constant, the type it has
	values:      [MAX_TYPE_PARAMETERS]i64, // a constant's value
	is_constant: bit_set[0 ..< MAX_TYPE_PARAMETERS;u8],
	count:       int,
}

// binds `$name` to a type; false when it was bound to another one already
bind_type :: proc(bindings: ^Bindings, name: Atom, type: Type) -> bool {
	for index in 0 ..< bindings.count do if bindings.names[index] == name {
		return index not_in bindings.is_constant && bindings.types[index] == type
	}
	if bindings.count == MAX_TYPE_PARAMETERS do return false
	bindings.names[bindings.count], bindings.types[bindings.count] = name, type
	bindings.count += 1
	return true
}

// binds `$name` to a constant of this type; false when it was bound to another value already
bind_constant :: proc(bindings: ^Bindings, name: Atom, type: Type, value: i64) -> bool {
	for index in 0 ..< bindings.count do if bindings.names[index] == name {
		return index in bindings.is_constant && bindings.types[index] == type && bindings.values[index] == value
	}
	if bindings.count == MAX_TYPE_PARAMETERS do return false
	index := bindings.count
	bindings.names[index], bindings.types[index], bindings.values[index] = name, type, value
	bindings.is_constant += {index}
	bindings.count += 1
	return true
}

// ---- generic procedures ----

check_generic_call :: proc(checker: ^Checker, call, generic: Node_Id) -> Type {
	tree := checker.tree
	name := atom_text(tree, tree.nodes[generic].atom)
	parameters := list_items(tree, tree.nodes[generic].slots[0])
	arguments := list_items(tree, tree.nodes[call].slots[1])
	types := check_each_argument(checker, arguments)
	if len(arguments) != len(parameters) {
		argument_count_error(checker, call, name, len(parameters), len(parameters), len(arguments))
		return TYPE_INVALID
	}
	for type in types do if type == TYPE_INVALID do return TYPE_INVALID

	bindings: Bindings
	for parameter, index in parameters {
		if !unify(checker, Node_Id(tree.nodes[parameter].slots[0]), types[index], &bindings) {
			type_error(checker, arguments[index], "argument %d of `%s` is %s, which doesn't fit its parameter", index + 1, name, phrase(checker, types[index]))
			return TYPE_INVALID
		}
	}
	instance := instantiate(checker, generic, bindings)

	// now that the parameter types are known, the arguments must fit them like in any call
	for argument, index in arguments {
		want := tree.types[list_items(tree, tree.nodes[instance].slots[0])[index]]
		have := is_untyped(checker, argument) ? check_value(checker, argument, want) : types[index]
		if !assignable(checker, want, argument, have) {
			type_error(checker, argument, "argument %d of `%s` must be %s, not %s", index + 1, name, phrase(checker, want), phrase(checker, have))
		}
	}
	tree.calls[call] = {.Instance, instance}
	return tree.types[instance]
}

// Matches a parameter's declared type against an argument's type, binding each `$T` it passes.
// A type with nothing generic in it is left for the ordinary check of the arguments
unify :: proc(checker: ^Checker, type_node: Node_Id, argument: Type, bindings: ^Bindings) -> bool {
	tree := checker.tree
	node := tree.nodes[type_node]
	entry := tree.type_entries[argument]
	#partial switch node.kind {
	case .PolymorphicType:
		return bind_type(bindings, node.atom, argument)
	case .GenericType:
		return unify_generic_type(checker, node, argument, bindings)
	case .PointerType:
		return entry.kind == .Pointer && unify(checker, Node_Id(node.slots[0]), entry.element, bindings)
	case .DynamicArrayType:
		return entry.kind == .Dynamic_Array && unify(checker, Node_Id(node.slots[0]), entry.element, bindings)
	case .SliceType:
		return entry.kind == .Slice && unify(checker, Node_Id(node.slots[0]), entry.element, bindings)
	case .ArrayType:
		return entry.kind == .Array && unify(checker, Node_Id(node.slots[1]), entry.element, bindings)
	case .SoaArrayType:
		return entry.kind == .Soa_Array && unify(checker, Node_Id(node.slots[1]), entry.element, bindings)
	}
	return true
}

// `Pair($A, $B)` against `Pair(i32, f32)`: the argument must be an instance of that template, and each of the
// pattern's arguments is matched against what the instance was given
unify_generic_type :: proc(checker: ^Checker, pattern: Node, argument: Type, bindings: ^Bindings) -> bool {
	tree := checker.tree
	instance, is_instance := instance_of(tree, argument)
	if !is_instance do return false
	template, found := lookup(checker, pattern.atom)
	if !found || template.node != instance.generic do return false
	parameters := list_items(tree, tree.nodes[instance.generic].slots[1])
	for part, index in list_items(tree, pattern.slots[0]) {
		if index in instance.is_constant {
			if tree.nodes[part].kind == .PolymorphicType {
				if !bind_constant(bindings, tree.nodes[part].atom, instance.bindings[index], instance.constants[index]) do return false
			} else if value, ok := constant_integer(checker, part); !ok || value != instance.constants[index] {
				return false
			}
		} else if is_pattern(tree, part) {
			if !unify(checker, part, instance.bindings[index], bindings) do return false
		} else if resolve_type_argument(checker, part) != instance.bindings[index] {
			return false
		}
	}
	return len(parameters) == len(list_items(tree, pattern.slots[0]))
}

// a type written with a `$T` somewhere in it: matched against a type instead of resolved
is_pattern :: proc(tree: ^Tree, node: Node_Id) -> bool {
	return has_polymorphic_type(tree, node)
}

// The instance for these bindings: one that exists already, or a new copy of the procedure checked here.
// It's checked with only the file's own names in scope, plus its type parameters
instantiate :: proc(checker: ^Checker, generic: Node_Id, bindings: Bindings) -> Node_Id {
	tree := checker.tree
	for instance in tree.instances do if same_instance(instance, generic, bindings) do return instance.declaration

	declaration := clone_subtree(tree, generic)
	grow_columns(tree)
	append(&tree.instances, new_instance(declaration, generic, bindings))

	saved := begin_instance(checker, generic, bindings)
	check_signature(checker, declaration)
	check_procedure(checker, declaration)
	end_instance(checker, saved)
	return declaration
}

// ---- generic types ----

// `Pair(i32, f32)` written as a type, or where an expression is (an argument, a `case`): the instance of the
// template `name` for those arguments, made now if this is the first use
generic_type :: proc(checker: ^Checker, node: Node_Id, name: Atom, arguments: []Node_Id) -> Type {
	tree := checker.tree
	symbol, found := lookup(checker, name)
	switch {
	case !found || symbol.kind != .Type_Name:
		unknown_type(checker, node, atom_text(tree, name))
		return TYPE_INVALID
	case !is_generic_record(tree, symbol.node):
		type_error(checker, node, "`%s` is not generic: it takes no arguments", atom_text(tree, name))
		return TYPE_INVALID
	}
	template := symbol.node
	parameters := list_items(tree, tree.nodes[template].slots[1])
	if len(parameters) > MAX_TYPE_PARAMETERS {
		type_error(checker, template, "a generic type can have at most %d parameters", MAX_TYPE_PARAMETERS)
		return TYPE_INVALID
	}
	if len(arguments) != len(parameters) {
		argument_count_error(checker, node, atom_text(tree, name), len(parameters), len(parameters), len(arguments))
		return TYPE_INVALID
	}
	bindings: Bindings
	for parameter, index in parameters {
		parameter_name := tree.nodes[parameter].atom
		if is_type_parameter(tree, parameter) {
			type := resolve_type_argument(checker, arguments[index])
			if type == TYPE_INVALID do return TYPE_INVALID
			bind_type(&bindings, parameter_name, type)
			continue
		}
		type := resolve_constant_parameter(checker, parameter)
		value, is_constant := constant_integer(checker, arguments[index])
		if !is_constant {
			type_error(checker, arguments[index], "`%s` of `%s` is a constant: write a number or a constant here", atom_text(tree, parameter_name), atom_text(tree, name))
			return TYPE_INVALID
		}
		if type == TYPE_INVALID do return TYPE_INVALID
		bind_constant(&bindings, parameter_name, type, value)
	}
	return instantiate_record(checker, template, bindings)
}

// `$T: typeid`: a parameter that is given a type
is_type_parameter :: proc(tree: ^Tree, parameter: Node_Id) -> bool {
	type_node := tree.nodes[Node_Id(tree.nodes[parameter].slots[0])]
	return type_node.kind == .Type && atom_text(tree, type_node.atom) == "typeid"
}

// the type of a constant parameter (`$N: int`): an integer or a bool, the constants there are
resolve_constant_parameter :: proc(checker: ^Checker, parameter: Node_Id) -> Type {
	tree := checker.tree
	type := resolve_type(checker, Node_Id(tree.nodes[parameter].slots[0]))
	if type != TYPE_INVALID && !is_integer(underlying_kind(tree, type)) && underlying_kind(tree, type) != .Bool {
		type_error(checker, parameter, "a constant parameter is an integer or a bool, not %s: write `typeid` for a type", phrase(checker, type))
		return TYPE_INVALID
	}
	return type
}

// The type of the template for these bindings: the one that exists already, or a copy of the declaration whose
// fields are resolved with the parameters bound. The copy is entered in tree.instances first, so the fields can
// name the type they're part of
instantiate_record :: proc(checker: ^Checker, template: Node_Id, bindings: Bindings) -> Type {
	tree := checker.tree
	for instance in tree.instances do if same_instance(instance, template, bindings) do return tree.types[instance.declaration]

	declaration := clone_subtree(tree, template)
	grow_columns(tree)
	tree.nodes[declaration].atom = intern(&tree.atoms, instance_name(checker, template, bindings))
	tree.nodes[declaration].slots[1] = 0 // it has its parameters bound: a struct like any other
	type := intern_type(tree, DECLARED_TYPE_KINDS[tree.nodes[template].kind], 0, 0, declaration)
	tree.types[declaration] = type
	append(&tree.instances, new_instance(declaration, template, bindings))

	saved := begin_instance(checker, template, bindings)
	check_type_declaration(checker, declaration)
	end_instance(checker, saved)
	return type
}

// `Pair(i32, f32)`: how the use is written
instance_name :: proc(checker: ^Checker, template: Node_Id, bindings: Bindings) -> string {
	tree := checker.tree
	builder := strings.builder_make(checker.temporary)
	strings.write_string(&builder, atom_text(tree, tree.nodes[template].atom))
	strings.write_string(&builder, "(")
	for index in 0 ..< bindings.count {
		if index > 0 do strings.write_string(&builder, ", ")
		if index in bindings.is_constant do fmt.sbprintf(&builder, "%d", bindings.values[index])
		else do write_type(tree, &builder, bindings.types[index])
	}
	strings.write_string(&builder, ")")
	return strings.to_string(builder)
}

// ---- instances ----

new_instance :: proc(declaration, generic: Node_Id, bindings: Bindings) -> Instance {
	instance := Instance{declaration = declaration, generic = generic, is_constant = bindings.is_constant}
	for index in 0 ..< bindings.count {
		instance.bindings[index] = bindings.types[index]
		instance.constants[index] = bindings.values[index]
	}
	return instance
}

same_instance :: proc(instance: Instance, generic: Node_Id, bindings: Bindings) -> bool {
	if instance.generic != generic || instance.is_constant != bindings.is_constant do return false
	for index in 0 ..< bindings.count {
		if instance.bindings[index] != bindings.types[index] || instance.constants[index] != bindings.values[index] do return false
	}
	return true
}

// what an instance changes about the checker while it is being checked: which names it sees, and the procedure
// around the place that asked for it
Saved_Scope :: struct {
	hidden_start, hidden_end: int,
	procedure:                Node_Id,
	result:                   Type,
	loops, breakables:        int,
	owner:                    Atom,
	scope_start:              int,
}

// Enters the world of an instance: the file's own names (and its package's), plus the parameters it was given.
// Outside a procedure body there are no locals to hide, so everything declared so far is the file's
begin_instance :: proc(checker: ^Checker, template: Node_Id, bindings: Bindings) -> Saved_Scope {
	saved := Saved_Scope {
		hidden_start = checker.hidden_start, hidden_end = checker.hidden_end,
		procedure = checker.procedure, result = checker.result, loops = checker.loops, breakables = checker.breakables,
		owner = checker.owner, scope_start = len(checker.symbols),
	}
	checker.instances += 1
	file_symbols := checker.procedure == 0 ? len(checker.symbols) : checker.file_symbols
	checker.hidden_start, checker.hidden_end = min(file_symbols, saved.scope_start), saved.scope_start
	enter_package(checker, template) // a generic of a package sees that package's names first
	for index in 0 ..< bindings.count {
		if index in bindings.is_constant do push_constant_parameter(checker, bindings.names[index], bindings.types[index], bindings.values[index])
		else do push_symbol(checker, {name = bindings.names[index], kind = .Type_Name, type = bindings.types[index]})
	}
	return saved
}

end_instance :: proc(checker: ^Checker, saved: Saved_Scope) {
	pop_scope(checker, saved.scope_start)
	checker.hidden_start, checker.hidden_end = saved.hidden_start, saved.hidden_end
	checker.procedure, checker.result, checker.loops, checker.breakables = saved.procedure, saved.result, saved.loops, saved.breakables
	checker.owner = saved.owner
	checker.instances -= 1
}

// `$N: int` bound to 16: a constant like any other, as far as array lengths and expressions can tell. It is made
// the way the file would have written it, `N :: 16`, with nodes that are in no list of the file
push_constant_parameter :: proc(checker: ^Checker, name: Atom, type: Type, value: i64) {
	tree := checker.tree
	literal := add_node(tree, Node{kind = .IntegerLiteral, atom = intern(&tree.atoms, fmt.tprintf("%d", abs(value)))})
	declared := literal
	if value < 0 do declared = add_node(tree, Node{kind = .Negate, slots = {u32(literal), 0, 0}})
	declaration := add_node(tree, Node{kind = .ConstantDeclaration, atom = name, slots = {u32(declared), 0, 0}})
	grow_columns(tree)
	tree.types[literal], tree.types[declared], tree.types[declaration] = type, type, type
	push_symbol(checker, {name = name, kind = .Constant, node = declaration, type = type})
}
