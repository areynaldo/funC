// Statements as C. C89 has no declarations after statements, so each local variable opens a scope of its own
// that lasts to the end of the block. Deferred statements are written out again at every way out of a block:
// its end, `return`, `break` and `continue`.
package c89

import "core:strings"

import "../../lang"

block :: proc(generator: ^Generator, block_node: lang.Node_Id) {
	if generator.tree.nodes[block_node].kind == .ElseIf do braces(generator, {block_node}) // an `else if`
	else do braces(generator, lang.list_items(generator.tree, generator.tree.nodes[block_node].slots[0]))
}

// `{ ... }` around statements; `prologue` lines come first, like a loop variable
braces :: proc(generator: ^Generator, statements: []lang.Node_Id, prologue: ..string) {
	open_scope(generator)
	for text in prologue do line(generator, "%s", text)
	mark := len(generator.defers)
	opened := 0
	for item in statements do statement(generator, item, &opened)
	emit_defers(generator, mark)
	resize(&generator.defers, mark)
	for _ in 0 ..< opened {
		close_scope(generator)
	}
	if generator.in_main && generator.indentation == 1 do line(generator, "return 0;")
	close_scope(generator)
}

// What waits for the end of a block: a `defer`red statement, or the putting back of `context` (`restore`, the number
// of the copy it was saved in) after the block assigned to it
Deferred :: struct {
	statement: lang.Node_Id,
	restore:   int,
}

// the deferred statements from `mark` on, the latest first
emit_defers :: proc(generator: ^Generator, mark: int) {
	outer := generator.emitting_defers
	generator.emitting_defers = true
	defer generator.emitting_defers = outer
	#reverse for deferred in generator.defers[mark:] {
		if deferred.restore > 0 {
			line(generator, "%s = funC_saved_context_%d;", context_variable(generator), deferred.restore)
			continue
		}
		ignored := 0
		statement(generator, deferred.statement, &ignored)
	}
}

// `context.allocator = arena`: the context is the program's one, so the block that changes it saves it first and
// puts it back when it ends, by any way out. What it calls meanwhile sees the change; what called it never does
context_assignment :: proc(generator: ^Generator, target, new_value: lang.Node_Id, opened: ^int) {
	if !generator.emitting_defers {
		open_scope(generator)
		generator.context_saves += 1
		line(generator, "funC_Context funC_saved_context_%d = %s;", generator.context_saves, context_variable(generator))
		opened^ += 1
		append(&generator.defers, Deferred{restore = generator.context_saves})
	}
	line(generator, "%s = %s;", value(generator, target, true), value(generator, new_value, true))
}

// is the target `context`, or a field of it
is_context :: proc(tree: ^lang.Tree, target: lang.Node_Id) -> bool {
	target := target
	for tree.nodes[target].kind == .Selector do target = lang.Node_Id(tree.nodes[target].slots[0])
	return tree.nodes[target].kind == .Identifier && lang.atom_text(tree, tree.nodes[target].atom) == "context"
}

statement :: proc(generator: ^Generator, statement_node: lang.Node_Id, opened: ^int) {
	tree := generator.tree
	node := tree.nodes[statement_node]
	first, second, third := lang.Node_Id(node.slots[0]), lang.Node_Id(node.slots[1]), lang.Node_Id(node.slots[2])
	if or_node := or_return_in(tree, statement_node); or_node != 0 && generator.or_return_open != or_node {
		or_return_statement(generator, statement_node, or_node, opened)
		return
	}
	#partial switch node.kind {
	case .Directive: // checked already; what it's attached to is a statement like any other
		if second != 0 do statement(generator, second, opened)
	case .VariableDeclaration, .TypedVariable:
		local_variable(generator, statement_node)
		opened^ += 1
	case .MultiVariable:
		opened^ += multi_variable(generator, statement_node)
	case .MultiAssignment:
		multi_assignment(generator, statement_node)
	case .NoBoundsCheck:
		saved := generator.bounds_checks
		generator.bounds_checks = false
		block(generator, first)
		generator.bounds_checks = saved
	case .Assignment:
		if is_context(tree, first) {
			context_assignment(generator, first, second, opened)
		} else if map_type := map_element_target(tree, first); map_type != 0 {
			base, key := lang.Node_Id(tree.nodes[first].slots[0]), lang.Node_Id(tree.nodes[first].slots[1])
			line(generator, "%s(&%s, %s, %s);", map_function(generator, map_type, "set"), value(generator, base), value(generator, key, true), value(generator, second, true))
		} else do line(generator, "%s = %s;", value(generator, first, true), value(generator, second, true))
	case .AddAssignment, .SubtractAssignment, .MultiplyAssignment, .DivideAssignment:
		if map_type := map_element_target(tree, first); map_type != 0 {
			// `m[k] += 1` reads the value (zero if the key is new), changes it and stores it back
			base, key := lang.Node_Id(tree.nodes[first].slots[0]), lang.Node_Id(tree.nodes[first].slots[1])
			operator := C_OPERATORS[node.kind][:1]
			line(generator, "%s(&%s, %s, %s %s %s);", map_function(generator, map_type, "set"), value(generator, base), value(generator, key, true),
				value(generator, first, true), operator, value(generator, second, true))
		} else do line(generator, "%s %s %s;", value(generator, first, true), C_OPERATORS[node.kind], value(generator, second, true))
	case .ForEachPair:
		pair_loop(generator, statement_node)
	case .If, .ElseIf:
		line(generator, "if (%s)", value(generator, first, true))
		block(generator, second)
		if third != 0 {
			line(generator, "else")
			block(generator, third)
		}
	case .While:
		line(generator, "while (%s)", value(generator, first, true))
		loop_body(generator, second)
	case .ForRange, .ForRangeInclusive:
		range_loop(generator, statement_node)
	case .ForEach:
		each_loop(generator, statement_node)
	case .Switch:
		switch_statement(generator, statement_node)
	case .TypeSwitch:
		type_switch_statement(generator, statement_node)
	case .Break:
		emit_defers(generator, generator.break_mark)
		line(generator, "break;")
	case .Continue:
		emit_defers(generator, generator.continue_mark)
		line(generator, "continue;")
	case .Defer:
		append(&generator.defers, Deferred{statement = first})
	case .Return:
		return_statement(generator, first)
	case .ExpressionStatement:
		expression_statement(generator, first)
	case .Unparsed:
		unsupported(generator, statement_node, "this line didn't parse, fix it before compiling")
	}
}

// `x := 1` and `x: int`: the variable is declared in a new scope; without a value it starts out zero
local_variable :: proc(generator: ^Generator, declaration: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[declaration]
	type := tree.types[declaration]
	name := c_name(generator, node.atom)
	open_scope(generator)
	if initial := declared_value(generator, declaration); initial != 0 {
		text := value(generator, initial, true)
		if mentions(text, name) {
			// `n := n * 2` reads the n it hides, but in C the new one is in scope from its own name on: the value is worked out first
			line(generator, "%sfunC_value = %s;", c_type(generator, type), text)
			text = "funC_value"
		}
		line(generator, "%s%s = %s;", c_type(generator, type), name, text)
	} else {
		#partial switch lang.underlying_kind(tree, type) {
		case .Array, .Soa_Array, .Slice, .Dynamic_Array, .Map, .Allocator, .Context, .Struct, .Union, .Tuple:
			generator.uses_string = true
			line(generator, "%s%s;", c_type(generator, type), name)
			line(generator, "memset(&%s, 0, sizeof %s);", name, name)
		case .String:
			line(generator, "%s%s = %s(\"\", 0L);", c_type(generator, type), name, string_helper(generator))
		case:
			line(generator, "%s%s = 0;", c_type(generator, type), name)
		}
	}
	line(generator, "(void)%s;", name) // a variable that's never used is no reason for the C compiler to complain
}

return_statement :: proc(generator: ^Generator, result: lang.Node_Id) {
	finish := generator.in_main ? "return 0;" : "return;"
	switch {
	case len(generator.defers) == 0 && result != 0:
		line(generator, "return %s;", value(generator, result, true))
	case len(generator.defers) == 0:
		line(generator, finish)
	case result != 0:
		// the value is worked out before the deferred statements run
		open_scope(generator)
		line(generator, "%sfunC_result = %s;", c_type(generator, generator.result_type), value(generator, result, true))
		emit_defers(generator, 0)
		line(generator, "return funC_result;")
		close_scope(generator)
	case:
		emit_defers(generator, 0)
		line(generator, finish)
	}
}

// a loop's body: a `break` or `continue` in it leaves behind only the defers made inside it
loop_body :: proc(generator: ^Generator, body: lang.Node_Id, prologue: ..string) {
	saved_break, saved_continue := generator.break_mark, generator.continue_mark
	generator.break_mark, generator.continue_mark = len(generator.defers), len(generator.defers)
	braces(generator, lang.list_items(generator.tree, generator.tree.nodes[body].slots[0]), ..prologue)
	generator.break_mark, generator.continue_mark = saved_break, saved_continue
}

// `for i in 0..<n`: n is worked out once
range_loop :: proc(generator: ^Generator, loop: lang.Node_Id) {
	node := generator.tree.nodes[loop]
	type := c_type(generator, generator.tree.types[loop])
	name := c_name(generator, node.atom)
	open_scope(generator)
	line(generator, "%sfunC_end = %s;", type, value(generator, lang.Node_Id(node.slots[1]), true))
	line(generator, "%s%s;", type, name)
	line(generator, "for (%s = %s; %s %s funC_end; %s++)", name, value(generator, lang.Node_Id(node.slots[0]), true), name, node.kind == .ForRange ? "<" : "<=", name)
	loop_body(generator, lang.Node_Id(node.slots[2]))
	close_scope(generator)
}

// Opens the C loop over an array, slice, dynamic array or string: the collection is in `funC_items`, the position in
// `funC_index`. Gives the C text of the element at that position. An array that's a variable is read in place, not copied
items_loop :: proc(generator: ^Generator, collection: lang.Node_Id) -> (element: string) {
	tree := generator.tree
	collection_type := lang.underlying(tree, tree.types[collection])
	entry := tree.type_entries[collection_type]
	if entry.kind == .Array {
		#partial switch tree.nodes[collection].kind {
		case .Identifier, .Selector, .Index, .Dereference:
			line(generator, "%s*funC_items = &%s;", c_type(generator, collection_type), value(generator, collection))
		case:
			line(generator, "%sfunC_copy = %s;", c_type(generator, collection_type), value(generator, collection, true))
			line(generator, "%s*funC_items = &funC_copy;", c_type(generator, collection_type))
		}
		line(generator, "long funC_index;")
		line(generator, "for (funC_index = 0; funC_index < %dL; funC_index++)", entry.count)
		return "funC_items->data[funC_index]"
	}
	line(generator, "%sfunC_items = %s;", c_type(generator, collection_type), value(generator, collection, true))
	line(generator, "long funC_index;")
	line(generator, "for (funC_index = 0; funC_index < funC_items.length; funC_index++)")
	return entry.kind == .String ? "(unsigned char)funC_items.data[funC_index]" : "funC_items.data[funC_index]"
}

// `for x in array`: x is a copy of each element
each_loop :: proc(generator: ^Generator, loop: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[loop]
	name := c_name(generator, node.atom)
	open_scope(generator)
	element := items_loop(generator, lang.Node_Id(node.slots[0]))
	declaration := temporary(generator, "%s%s = %s;", c_type(generator, tree.types[loop]), name, element)
	loop_body(generator, lang.Node_Id(node.slots[1]), declaration, temporary(generator, "(void)%s;", name))
	close_scope(generator)
}

// `case 1, 2:` becomes a label for each; every case ends with a `break`: funC cases don't fall through
switch_statement :: proc(generator: ^Generator, statement_node: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[statement_node]
	line(generator, "switch (%s)", value(generator, lang.Node_Id(node.slots[0]), true))
	open_scope(generator)
	saved_break := generator.break_mark
	generator.break_mark = len(generator.defers)
	for case_node in lang.list_items(tree, node.slots[1]) {
		values := lang.list_items(tree, tree.nodes[case_node].slots[0])
		if len(values) == 0 do line(generator, "default:")
		for case_value in values {
			text, _ := constant(generator, case_value, 0, bare = true)
			line(generator, "case %s:", text)
		}
		braces(generator, lang.list_items(tree, tree.nodes[case_node].slots[1]))
		line(generator, "break;")
	}
	generator.break_mark = saved_break
	close_scope(generator)
}

// `switch shape in value`: on the union's tag, and the name is bound to what the case holds
type_switch_statement :: proc(generator: ^Generator, statement_node: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[statement_node]
	subject := lang.Node_Id(node.slots[0])
	union_type := tree.types[subject]
	name := c_name(generator, node.atom)
	open_scope(generator)
	line(generator, "%sfunC_subject = %s;", c_type(generator, union_type), value(generator, subject, true))
	line(generator, "switch (funC_subject.tag)")
	open_scope(generator)
	saved_break := generator.break_mark
	generator.break_mark = len(generator.defers)
	for case_node in lang.list_items(tree, node.slots[1]) {
		values := lang.list_items(tree, tree.nodes[case_node].slots[0])
		binding := tree.types[case_node]
		tag := 0
		if len(values) == 0 do line(generator, "default:")
		for case_value in values {
			tag = tree.types[case_value] == lang.TYPE_NIL ? 0 : lang.variant_tag(tree, union_type, tree.types[case_value])
			line(generator, "case %d:", tag)
		}
		declaration := temporary(generator, "%s%s = funC_subject;", c_type(generator, binding), name)
		if binding != union_type do declaration = temporary(generator, "%s%s = funC_subject.data.variant_%d;", c_type(generator, binding), name, tag - 1)
		braces(generator, lang.list_items(tree, tree.nodes[case_node].slots[1]), declaration, temporary(generator, "(void)%s;", name))
		line(generator, "break;")
	}
	generator.break_mark = saved_break
	close_scope(generator)
	close_scope(generator)
}

// a call whose value isn't used. `fmt.print` and `fmt.println` write each argument by its type
expression_statement :: proc(generator: ^Generator, expression: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[expression]
	if node.kind != .FunctionCall {
		line(generator, "(void)%s;", value(generator, expression))
		return
	}
	callee := tree.nodes[node.slots[0]]
	// the checker never looked at the base of a package member, so it has no type
	if callee.kind == .Selector && tree.types[callee.slots[0]] == lang.TYPE_INVALID {
		arguments := lang.list_items(tree, node.slots[1])
		parts := make([dynamic]string, 0, 2 * len(arguments) + 1, generator.temporary)
		for argument, index in arguments {
			if index > 0 do append(&parts, "putchar(' ');")
			append(&parts, print_value(generator, argument))
		}
		if lang.atom_text(tree, callee.atom) == "println" do append(&parts, "putchar('\\n');")
		if len(parts) > 0 do line(generator, "%s", strings.join(parts[:], " ", generator.temporary))
		return
	}
	line(generator, "%s;", value(generator, expression, true))
}

// a statement that prints one value, by its type
print_value :: proc(generator: ^Generator, argument: lang.Node_Id) -> string {
	text := value(generator, argument, true)
	#partial switch lang.underlying_kind(generator.tree, generator.tree.types[argument]) {
	case .I8, .I16, .I32, .Enum: return temporary(generator, "printf(\"%%ld\", (long)%s);", value(generator, argument))
	case .U8, .U16, .U32, .Bit_Set:    return temporary(generator, "printf(\"%%lu\", (unsigned long)%s);", value(generator, argument))
	case .I64:                         return temporary(generator, "%s(%s);", print_64_helper(generator, true), text)
	case .U64:                         return temporary(generator, "%s(%s);", print_64_helper(generator, false), text)
	case .String:                      return temporary(generator, "%s(%s);", print_string_helper(generator), text)
	case .F32, .F64:                   return temporary(generator, "printf(\"%%g\", (double)%s);", value(generator, argument))
	case .Pointer:                     return temporary(generator, "printf(\"%%p\", (void *)%s);", value(generator, argument))
	case .Bool:                        return temporary(generator, "fputs((%s) ? \"true\" : \"false\", stdout);", text)
	case .Nil:                         return "fputs(\"nil\", stdout);"
	}
	return temporary(generator, "fputs(%s, stdout);", text)
}

// whether `name` stands as a word in generated `text` (a field of the same name counts: the value is then worked out first, which is harmless)
mentions :: proc(text, name: string) -> bool {
	for start := 0; start + len(name) <= len(text); start += 1 {
		if text[start:start + len(name)] != name do continue
		if start > 0 && lang.is_word(text[start - 1]) do continue
		if start + len(name) < len(text) && lang.is_word(text[start + len(name)]) do continue
		return true
	}
	return false
}

// `a, b := f()`: the results are kept in a variable of their own, and each name is a scope that takes one
multi_variable :: proc(generator: ^Generator, statement: lang.Node_Id) -> (scopes: int) {
	tree := generator.tree
	node := tree.nodes[statement]
	source := lang.Node_Id(node.slots[1])
	open_scope(generator)
	line(generator, "%sfunC_results = %s;", c_type(generator, tree.types[source]), value(generator, source, true))
	scopes = 1
	for name, index in lang.list_items(tree, node.slots[0]) {
		text := lang.atom_text(tree, tree.nodes[name].atom)
		if text == "_" do continue
		scopes += 1
		open_scope(generator)
		line(generator, "%s%s = funC_results.f%d;", c_type(generator, tree.types[name]), c_name(generator, tree.nodes[name].atom), index)
		line(generator, "(void)%s;", c_name(generator, tree.nodes[name].atom))
	}
	return
}

// `a, b = f()`
multi_assignment :: proc(generator: ^Generator, statement: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[statement]
	source := lang.Node_Id(node.slots[1])
	open_scope(generator)
	line(generator, "%sfunC_results = %s;", c_type(generator, tree.types[source]), value(generator, source, true))
	for target, index in lang.list_items(tree, node.slots[0]) {
		if tree.nodes[target].kind == .Identifier && lang.atom_text(tree, tree.nodes[target].atom) == "_" do continue
		line(generator, "%s = funC_results.f%d;", value(generator, target, true), index)
	}
	close_scope(generator)
}

// the `or_return` that is the whole right side of a statement, or 0
or_return_in :: proc(tree: ^lang.Tree, statement: lang.Node_Id) -> lang.Node_Id {
	node := tree.nodes[statement]
	value: lang.Node_Id
	#partial switch node.kind {
	case .VariableDeclaration, .ExpressionStatement: value = lang.Node_Id(node.slots[0])
	case .TypedVariable, .Assignment, .MultiVariable, .MultiAssignment: value = lang.Node_Id(node.slots[1])
	}
	return value != 0 && tree.nodes[value].kind == .OrReturn ? value : 0
}

// `x := f() or_return`: the call is made and its last result looked at in a scope of its own, then the
// statement is written as usual, reading the other results from there
or_return_statement :: proc(generator: ^Generator, statement_node, or_node: lang.Node_Id, opened: ^int) {
	tree := generator.tree
	operand := lang.Node_Id(tree.nodes[or_node].slots[0])
	operand_type := tree.types[operand]
	open_scope(generator)
	line(generator, "%sfunC_operand = %s;", c_type(generator, operand_type), value(generator, operand, true))
	last := "funC_operand"
	if lang.type_kind(tree, operand_type) == .Tuple do last = temporary(generator, "funC_operand.f%d", len(lang.procedure_parameters(tree, operand_type)) - 1)
	line(generator, "if (!(%s)) {{", last)
	generator.indentation += 1
	if lang.type_kind(tree, generator.result_type) == .Tuple {
		// the other results are zero, the last is what failed
		generator.uses_string = true
		results := lang.procedure_parameters(tree, generator.result_type)
		line(generator, "%sfunC_failure;", c_type(generator, generator.result_type))
		line(generator, "memset(&funC_failure, 0, sizeof funC_failure);")
		line(generator, "funC_failure.f%d = %s;", len(results) - 1, last)
		emit_defers(generator, 0)
		line(generator, "return funC_failure;")
	} else {
		if len(generator.defers) > 0 {
			line(generator, "%sfunC_result = %s;", c_type(generator, generator.result_type), last)
			emit_defers(generator, 0)
			line(generator, "return funC_result;")
		} else do line(generator, "return %s;", last)
	}
	close_scope(generator)
	if tree.nodes[statement_node].kind == .ExpressionStatement {
		close_scope(generator)
		return
	}
	count := 0
	generator.or_return_open = or_node
	statement(generator, statement_node, &count)
	generator.or_return_open = 0
	#partial switch tree.nodes[statement_node].kind {
	case .Assignment, .MultiAssignment:
		close_scope(generator)
	case:
		opened^ += 1 + count // the names it declares live to the end of the block, and so does this scope
	}
}

// the map type when `target` is `m[k]`, else 0
map_element_target :: proc(tree: ^lang.Tree, target: lang.Node_Id) -> lang.Type {
	if tree.nodes[target].kind != .Index do return 0
	base := lang.underlying(tree, tree.types[lang.Node_Id(tree.nodes[target].slots[0])])
	return lang.type_kind(tree, base) == .Map ? base : 0
}

// `for value, index in items` and `for key, value in map`
pair_loop :: proc(generator: ^Generator, loop: lang.Node_Id) {
	tree := generator.tree
	node := tree.nodes[loop]
	names := lang.list_items(tree, node.slots[0])
	collection, body := lang.Node_Id(node.slots[1]), lang.Node_Id(node.slots[2])
	collection_type := lang.underlying(tree, tree.types[collection])
	entry := tree.type_entries[collection_type]
	first_name, second_name := c_name(generator, tree.nodes[names[0]].atom), c_name(generator, tree.nodes[names[1]].atom)
	open_scope(generator)
	// the declarations come first (C89)
	prologue := make([dynamic]string, generator.temporary)
	if entry.kind == .Map {
		line(generator, "%sfunC_items = %s;", c_type(generator, collection_type), value(generator, collection, true))
		line(generator, "long funC_index;")
		line(generator, "for (funC_index = 0; funC_index < funC_items.capacity; funC_index++)")
		append(&prologue, temporary(generator, "%s%s = funC_items.keys[funC_index];", c_type(generator, lang.Type(entry.count)), first_name))
		append(&prologue, temporary(generator, "%s%s = funC_items.values[funC_index];", c_type(generator, entry.element), second_name))
	} else {
		element := items_loop(generator, collection)
		append(&prologue, temporary(generator, "%s%s = %s;", c_type(generator, tree.types[names[0]]), first_name, element))
		append(&prologue, temporary(generator, "%s%s = (%s)funC_index;", c_type(generator, lang.TYPE_I32), second_name, c_type_name(generator, lang.TYPE_I32)))
	}
	append(&prologue, temporary(generator, "(void)%s;", first_name), temporary(generator, "(void)%s;", second_name))
	// a map slot that holds nothing is skipped right after
	if entry.kind == .Map do append(&prologue, "if (funC_items.state[funC_index] != 1) continue;")
	loop_body(generator, body, ..prologue[:])
	close_scope(generator)
}
