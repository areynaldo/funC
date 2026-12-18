// Generic procedures: `max :: proc(a: $T, b: T) -> T`. A call binds each `$T` to the type of its
// argument and instantiates the procedure: a copy of its declaration, checked with T meaning that type.
// Instances live in tree.instances, next to the file's declarations rather than in them, and the
// backend emits each one as a procedure of its own.
package lang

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

	names: [MAX_TYPE_PARAMETERS]Atom
	bound: [MAX_TYPE_PARAMETERS]Type
	count := 0
	for parameter, index in parameters {
		if !unify(tree, Node_Id(tree.nodes[parameter].slots[0]), types[index], &names, &bound, &count) {
			type_error(checker, arguments[index], "argument %d of `%s` is %s, which doesn't fit its parameter", index + 1, name, phrase(checker, types[index]))
			return TYPE_INVALID
		}
	}
	instance := instantiate(checker, generic, names, bound, count)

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
unify :: proc(tree: ^Tree, type_node: Node_Id, argument: Type, names: ^[MAX_TYPE_PARAMETERS]Atom, bound: ^[MAX_TYPE_PARAMETERS]Type, count: ^int) -> bool {
	node := tree.nodes[type_node]
	entry := tree.type_entries[argument]
	#partial switch node.kind {
	case .PolymorphicType:
		for index in 0 ..< count^ do if names[index] == node.atom do return bound[index] == argument
		if count^ == MAX_TYPE_PARAMETERS do return false
		names[count^], bound[count^] = node.atom, argument
		count^ += 1
	case .PointerType:
		return entry.kind == .Pointer && unify(tree, Node_Id(node.slots[0]), entry.element, names, bound, count)
	case .DynamicArrayType:
		return entry.kind == .Dynamic_Array && unify(tree, Node_Id(node.slots[0]), entry.element, names, bound, count)
	case .SliceType:
		return entry.kind == .Slice && unify(tree, Node_Id(node.slots[0]), entry.element, names, bound, count)
	case .ArrayType:
		return entry.kind == .Array && unify(tree, Node_Id(node.slots[1]), entry.element, names, bound, count)
	case .SoaArrayType:
		return entry.kind == .Soa_Array && unify(tree, Node_Id(node.slots[1]), entry.element, names, bound, count)
	}
	return true
}

// The instance for these types: one that exists already, or a new copy of the procedure checked here.
// It's checked with only the file's own names in scope, plus its type parameters
instantiate :: proc(checker: ^Checker, generic: Node_Id, names: [MAX_TYPE_PARAMETERS]Atom, bound: [MAX_TYPE_PARAMETERS]Type, count: int) -> Node_Id {
	tree := checker.tree
	for instance in tree.instances do if instance.generic == generic && instance.bindings == bound do return instance.declaration

	declaration := clone_subtree(tree, generic)
	grow_columns(tree)
	append(&tree.instances, Instance{declaration, generic, bound})

	outer_hidden_start, outer_hidden_end := checker.hidden_start, checker.hidden_end
	outer_procedure, outer_result, outer_loops, outer_breakables := checker.procedure, checker.result, checker.loops, checker.breakables
	scope_start := len(checker.symbols)
	checker.hidden_start, checker.hidden_end = min(checker.file_symbols, scope_start), scope_start
	for index in 0 ..< count do push_symbol(checker, {name = names[index], kind = .Type_Name, type = bound[index]})
	check_signature(checker, declaration)
	check_procedure(checker, declaration)
	pop_scope(checker, scope_start)
	checker.hidden_start, checker.hidden_end = outer_hidden_start, outer_hidden_end
	checker.procedure, checker.result, checker.loops, checker.breakables = outer_procedure, outer_result, outer_loops, outer_breakables
	return declaration
}
