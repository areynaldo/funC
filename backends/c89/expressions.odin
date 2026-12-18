// Expressions as C. Every operation is parenthesized, so C's precedence never has to agree with ours.
package c89

import "core:fmt"
import "core:strconv"
import "core:strings"

import "../../lang"

// An expression as C. `bare` leaves off the outermost pair of parentheses, where nothing surrounds it:
// `if (a < b)`, not `if ((a < b))`. A value that a union stores is wrapped in the call that stores it
value :: proc(generator: ^Generator, expression: lang.Node_Id, bare := false) -> string {
	target := generator.tree.targets[expression]
	if target == 0 do return plain_value(generator, expression, bare)
	have := generator.tree.types[expression]
	if have == lang.TYPE_NIL do return temporary(generator, "%s()", wrap_helper(generator, target, 0))
	return temporary(generator, "%s(%s)", wrap_helper(generator, target, lang.variant_tag(generator.tree, target, have)), plain_value(generator, expression, true))
}

// whether the type is narrower than C's arithmetic: its results must be cut back to size
is_small :: proc(generator: ^Generator, type: lang.Type) -> bool {
	#partial switch lang.underlying_kind(generator.tree, type) {
	case .I8, .I16, .U8, .U16: return true
	}
	return false
}

// `text` in parentheses, unless nothing surrounds it
parenthesized :: proc(generator: ^Generator, text: string, bare: bool) -> string {
	return bare ? text : temporary(generator, "(%s)", text)
}

// an operation's text, in parentheses; cut back to the type's size when it's a narrow one
operation :: proc(generator: ^Generator, type: lang.Type, text: string, bare: bool) -> string {
	if is_small(generator, type) do return temporary(generator, "((%s)(%s))", c_type_name(generator, type), text)
	return parenthesized(generator, text, bare)
}

number_literal :: proc(generator: ^Generator, text: string, type: lang.Type, is_float_literal: bool) -> string {
	kind := lang.underlying_kind(generator.tree, type)
	switch {
	case kind == .F32:             return temporary(generator, is_float_literal ? "%sf" : "%s.0f", text)
	case kind == .F64:             return temporary(generator, is_float_literal ? "%s" : "%s.0", text)
	case kind == .U32:             return temporary(generator, "%sUL", text)
	case kind == .I64, kind == .U64:
		// C89 has no suffix for 64 bits: a big one is made from its two halves
		value, _ := strconv.parse_u64_maybe_prefixed(text)
		c_integer := c_type_name(generator, type)
		if value <= 2147483647 do return temporary(generator, "((%s)%dL)", c_integer, value)
		return temporary(generator, "(((%s)%dUL << 32) | (%s)%dUL)", c_integer, value >> 32, c_integer, value & 0xFFFFFFFF)
	}
	return text
}

plain_value :: proc(generator: ^Generator, expression: lang.Node_Id, bare: bool) -> string {
	tree := generator.tree
	node := tree.nodes[expression]
	type := tree.types[expression]
	first := lang.Node_Id(node.slots[0])
	text := lang.atom_text(tree, node.atom)
	#partial switch node.kind {
	case .StringLiteral:
		if lang.underlying_kind(tree, type) == .CString do return temporary(generator, "\"%s\"", text)
		return temporary(generator, "%s(\"%s\", %dL)", string_helper(generator), text, c_escaped_length(text))
	case .Tuple:
		// `return a, b`: the results in the struct the procedure gives back, built by a generated function
		parts := make([dynamic]string, generator.temporary)
		append(&parts, value(generator, first, true), value(generator, lang.Node_Id(node.slots[1]), true))
		for each in lang.list_items(tree, node.slots[2]) do append(&parts, value(generator, each, true))
		return temporary(generator, "%s(%s)", tuple_helper(generator, type), strings.join(parts[:], ", ", generator.temporary))
	case .CharLiteral:
		number, _ := lang.char_value(text)
		return number_literal(generator, temporary(generator, "%d", number), type, false)
	case .IntegerLiteral:
		return number_literal(generator, text, type, false)
	case .FloatLiteral:
		return number_literal(generator, text, type, true)
	case .Identifier:
		switch text {
		case "true": return "1"
		case "false", "nil": return "0"
		}
		return c_name(generator, node.atom)
	case .Negate:
		return operation(generator, type, temporary(generator, "-%s", value(generator, first)), bare)
	case .Not:
		return parenthesized(generator, temporary(generator, "!%s", value(generator, first)), bare)
	case .BitNot:
		return operation(generator, type, temporary(generator, "~%s", value(generator, first)), bare)
	case .AddressOf:
		return temporary(generator, "(&%s)", value(generator, first))
	case .ProcedureLiteral:
		return literal_name(generator, expression)
	case .OrReturn:
		// its check was written before the statement (or_return_preamble): what's left is the results before the last
		if lang.type_kind(tree, tree.types[first]) != .Tuple do return "0"
		count := len(lang.procedure_parameters(tree, tree.types[first]))
		if count == 2 do return "funC_operand.f0"
		parts := make([dynamic]string, generator.temporary)
		for index in 0 ..< count - 1 do append(&parts, temporary(generator, "funC_operand.f%d", index))
		return temporary(generator, "%s(%s)", tuple_helper(generator, type), strings.join(parts[:], ", ", generator.temporary))
	case .Dereference:
		return temporary(generator, "(*%s)", value(generator, first))
	case .Selector:
		return selector_value(generator, expression)
	case .Index:
		return index_value(generator, expression)
	case .SliceExpression:
		return slice_value(generator, expression)
	case .CompositeLiteral:
		return literal_value(generator, expression)
	case .FunctionCall:
		return call_value(generator, expression)
	}
	if node.kind in lang.BINARY do return binary_value(generator, expression, bare)
	unsupported(generator, expression, "the C89 backend can't compile this expression yet")
	return "0"
}

binary_value :: proc(generator: ^Generator, expression: lang.Node_Id, bare: bool) -> string {
	tree := generator.tree
	node := tree.nodes[expression]
	left_id, right_id := lang.Node_Id(node.slots[0]), lang.Node_Id(node.slots[1])
	left, right := value(generator, left_id), value(generator, right_id)
	open, close := bare ? "" : "(", bare ? "" : ")"
	operand_kind := lang.underlying_kind(tree, tree.types[left_id])
	#partial switch node.kind {
	case .In:
		if map_type := lang.underlying(tree, tree.types[right_id]); lang.type_kind(tree, map_type) == .Map {
			return temporary(generator, "%s(%s, %s)", map_function(generator, map_type, "has"), right, left)
		}
		return temporary(generator, "((%s & (1UL << %s)) != 0)", right, left)
	case .Subtract:
		if operand_kind == .Bit_Set do return temporary(generator, "%s%s & ~%s%s", open, left, right, close)
	case .Equal, .NotEqual, .Less, .LessEqual, .Greater, .GreaterEqual:
		if operand_kind == .String {
			// == and != on strings compare what they say
			return temporary(generator, "%s%s(%s, %s) %s 0%s", open, string_compare_helper(generator), left, right, C_OPERATORS[node.kind], close)
		}
	}
	// a slice or dynamic array is nil when it has no memory
	if node.kind == .Equal || node.kind == .NotEqual {
		right_kind := lang.underlying_kind(tree, tree.types[right_id])
		if (right_kind == .Nil && (operand_kind == .Slice || operand_kind == .Dynamic_Array)) {
			return temporary(generator, "(%s.data %s 0)", left, C_OPERATORS[node.kind])
		}
		if (operand_kind == .Nil && (right_kind == .Slice || right_kind == .Dynamic_Array)) {
			return temporary(generator, "(%s.data %s 0)", right, C_OPERATORS[node.kind])
		}
	}
	text := temporary(generator, "%s %s %s", left, C_OPERATORS[node.kind], right)
	#partial switch node.kind {
	case .Add, .Subtract, .Multiply, .ShiftLeft: return operation(generator, tree.types[expression], text, bare)
	}
	return parenthesized(generator, text, bare)
}

// `point.x`, `pointer.x`, `Color.Red`, `points[i].x` for an #soa array
selector_value :: proc(generator: ^Generator, expression: lang.Node_Id) -> string {
	tree := generator.tree
	node := tree.nodes[expression]
	base := lang.Node_Id(node.slots[0])
	base_type := tree.types[base]
	name := c_name(generator, node.atom)
	if tree.calls[expression].kind == .Member do return c_name(generator, tree.nodes[tree.calls[expression].target].atom)
	#partial switch lang.underlying_kind(tree, base_type) {
	case .Enum:
		return temporary(generator, "%s_%s", mangled_name(generator, base_type), name)
	case .Pointer:
		return temporary(generator, "%s->%s", value(generator, base), name)
	}
	if base_node := tree.nodes[base]; base_node.kind == .Index {
		collection := lang.Node_Id(base_node.slots[0])
		if entry := tree.type_entries[lang.underlying(tree, tree.types[collection])]; entry.kind == .Soa_Array {
			return temporary(generator, "%s.%s[%s]", value(generator, collection), name, checked_index(generator, lang.Node_Id(base_node.slots[1]), int(entry.count)))
		}
	}
	return temporary(generator, "%s.%s", value(generator, base), name)
}

// an index, checked against the length of an array unless checking is off
checked_index :: proc(generator: ^Generator, index: lang.Node_Id, length: int) -> string {
	// an index that is a number written out was checked against the array's length when the program was
	if !generator.bounds_checks || generator.tree.nodes[index].kind == .IntegerLiteral do return value(generator, index, true)
	return temporary(generator, "%s((long)%s, %dL)", check_index_helper(generator), value(generator, index), length)
}

index_value :: proc(generator: ^Generator, expression: lang.Node_Id) -> string {
	tree := generator.tree
	node := tree.nodes[expression]
	base, index := lang.Node_Id(node.slots[0]), lang.Node_Id(node.slots[1])
	collection := lang.underlying(tree, tree.types[base])
	entry := tree.type_entries[collection]
	#partial switch entry.kind {
	case .Array:
		return temporary(generator, "%s.data[%s]", value(generator, base), checked_index(generator, index, int(entry.count)))
	case .Slice, .Dynamic_Array:
		if generator.bounds_checks {
			return temporary(generator, "(*%s(%s, (long)%s))", slice_element_helper(generator, collection), value(generator, base, true), value(generator, index, true))
		}
		return temporary(generator, "%s.data[%s]", value(generator, base), value(generator, index, true))
	case .Map:
		// a lookup: the value, or a zero one; the two results of `v, ok := m[k]` when the tree says so
		if lang.type_kind(tree, tree.types[expression]) == .Tuple {
			return temporary(generator, "%s(%s, %s)", map_lookup_helper(generator, collection, tree.types[expression]), value(generator, base, true), value(generator, index, true))
		}
		return temporary(generator, "%s(%s, %s)", map_function(generator, collection, "get"), value(generator, base, true), value(generator, index, true))
	case .String:
		if generator.bounds_checks do return temporary(generator, "%s(%s, (long)%s)", string_at_helper(generator), value(generator, base, true), value(generator, index, true))
		return temporary(generator, "((unsigned char)%s.data[%s])", value(generator, base), value(generator, index, true))
	}
	unsupported(generator, expression, "an `#soa` element can only be used through a field")
	return "0"
}

// `array[low:high]` and `slice[low:high]`
slice_value :: proc(generator: ^Generator, expression: lang.Node_Id) -> string {
	tree := generator.tree
	node := tree.nodes[expression]
	base := lang.Node_Id(node.slots[0])
	low := node.slots[1] != 0 ? value(generator, lang.Node_Id(node.slots[1]), true) : "0"
	high := node.slots[2] != 0 ? value(generator, lang.Node_Id(node.slots[2]), true) : "0"
	to_end := node.slots[2] == 0 ? 1 : 0
	slice := tree.types[expression]
	collection := lang.underlying(tree, tree.types[base])
	if tree.type_entries[collection].kind == .String {
		return temporary(generator, "%s(%s, %s, %s, %d)", substring_helper(generator), value(generator, base, true), low, high, to_end)
	}
	if tree.type_entries[collection].kind == .Array {
		return temporary(generator, "%s(&%s.data[0], %dL, %s, %s, %d)", slice_of_helper(generator, slice), value(generator, base), tree.type_entries[collection].count, low, high, to_end)
	}
	return temporary(generator, "%s(%s, %s, %s, %d)", reslice_helper(generator, slice, collection), value(generator, base, true), low, high, to_end)
}

// `Point{1, 2}`: a call of the function made for that literal; a bit_set's members are or'ed together
literal_value :: proc(generator: ^Generator, expression: lang.Node_Id) -> string {
	tree := generator.tree
	elements := lang.list_items(tree, tree.nodes[expression].slots[1])
	type := tree.types[expression]
	parts := make([dynamic]string, generator.temporary)
	if lang.underlying_kind(tree, type) == .Bit_Set {
		for element in elements do append(&parts, temporary(generator, "(1UL << %s)", value(generator, element)))
		return len(parts) == 0 ? "0UL" : temporary(generator, "(%s)", strings.join(parts[:], " | ", generator.temporary))
	}
	// which field each value sets: its position, or the name written before it
	fields := make([]int, len(elements), generator.temporary)
	members := lang.underlying_kind(tree, type) == .Struct ? lang.type_members(tree, lang.underlying(tree, type)) : nil
	for element, index in elements {
		fields[index] = lang.literal_field(tree, members, element, index)
		append(&parts, value(generator, lang.literal_element_value(tree, element), true))
	}
	if lang.underlying_kind(tree, type) == .Slice && len(elements) > 0 do return slice_literal_value(generator, expression, type, parts[:])
	return temporary(generator, "%s(%s)", literal_helper(generator, type, fields), strings.join(parts[:], ", ", generator.temporary))
}

// `[]int{1, 2}`: the elements go in an array that lives to the end of the procedure, and the slice points
// into it: the way Odin keeps them on the stack. The array is declared at the top of the procedure
// (C89), and filled by the expression, which is a comma expression ending in the slice
slice_literal_value :: proc(generator: ^Generator, expression: lang.Node_Id, slice: lang.Type, elements: []string) -> string {
	// a literal that is written twice (a print asks for its value two ways) still has one array
	name, known := generator.literal_names[expression]
	if !known {
		storage := lang.intern_type(generator.tree, .Array, lang.type_element(generator.tree, lang.underlying(generator.tree, slice)), u32(len(elements)))
		name = strings.clone(temporary(generator, "funC_literal_%d", len(generator.literal_names)), generator.temporary)
		generator.literal_names[expression] = name
		append(&generator.hoisted, temporary(generator, "%s%s;", c_type(generator, storage), name))
	}
	parts := make([dynamic]string, generator.temporary)
	for element, index in elements do append(&parts, temporary(generator, "%s.data[%d] = %s", name, index, element))
	append(&parts, temporary(generator, "%s(&%s.data[0], %dL, 0L, 0L, 1)", slice_of_helper(generator, lang.underlying(generator.tree, slice)), name, len(elements)))
	return temporary(generator, "(%s)", strings.join(parts[:], ", ", generator.temporary))
}

call_value :: proc(generator: ^Generator, call: lang.Node_Id) -> string {
	tree := generator.tree
	node := tree.nodes[call]
	callee := lang.Node_Id(node.slots[0])
	arguments := lang.list_items(tree, node.slots[1])
	info := tree.calls[call]
	switch info.kind {
	case .Builtin:
		return builtin_value(generator, call)
	case .Conversion:
		return conversion_text(generator, value(generator, arguments[0]), tree.types[arguments[0]], tree.types[call])
	case .Instance, .Procedure:
		parts := make([dynamic]string, 0, len(arguments), generator.temporary)
		// a callback handed to C: the header's own function type (`const void *` parameters, `__stdcall`) is not one we can
		// spell, so the address goes as a plain pointer, which C accepts for a function pointer
		calls_c := info.kind == .Procedure && info.target != 0 && .Foreign in tree.nodes[info.target].flags
		fixed := len(arguments)
		variadic := info.kind == .Procedure && info.target != 0 && lang.is_variadic(tree, info.target)
		if variadic do fixed = len(lang.list_items(tree, tree.nodes[info.target].slots[0])) - 1
		for argument in arguments[:fixed] {
			text := value(generator, argument, true)
			if calls_c && lang.underlying_kind(tree, tree.types[argument]) == .Procedure do text = temporary(generator, "((void *)%s)", text)
			append(&parts, text)
		}
		if variadic {
			// the extra arguments become a slice, over an array that lives to the end of the procedure
			rest := make([dynamic]string, 0, len(arguments), generator.temporary)
			for argument in arguments[fixed:] do append(&rest, value(generator, argument, true))
			parameters := lang.list_items(tree, tree.nodes[info.target].slots[0])
			slice := lang.underlying(tree, tree.types[parameters[fixed]])
			if len(rest) == 0 do append(&parts, temporary(generator, "%s(0, 0L, 0L, 0L, 1)", slice_of_helper(generator, slice)))
			else do append(&parts, slice_literal_value(generator, call, slice, rest[:]))
		}
		name := info.kind == .Instance ? procedure_name(generator, info.target) : value(generator, callee)
		return temporary(generator, "%s(%s)", name, strings.join(parts[:], ", ", generator.temporary))
	case .Member: // a callee, never a call itself
	}
	return "0"
}

// a value as another type: a cast, except where the bytes are read another way (a string and its bytes)
conversion_text :: proc(generator: ^Generator, text: string, have, target: lang.Type) -> string {
	tree := generator.tree
	from, to := lang.underlying_kind(tree, have), lang.underlying_kind(tree, target)
	// each is a call, so the value is written once, whatever it is
	switch {
	case to == .String && from == .Slice:
		name := temporary(generator, "funC_bytes_to_string_%s", mangled_name(generator, lang.underlying(tree, have)))
		return temporary(generator, "%s(%s)", helper(generator, name, temporary(generator, `static funC_String %s(%s bytes)
{{
    funC_String result;
    result.data = (const char *)bytes.data;
    result.length = bytes.length;
    return result;
}}
`, name, c_type_name(generator, lang.underlying(tree, have)))), text)
	case to == .String && from == .CString:
		generator.uses_standard_library = true
		c_type(generator, lang.TYPE_STRING)
		return temporary(generator, "%s(%s)", helper(generator, "funC_cstring_to_string", `static funC_String funC_cstring_to_string(const char *text)
{
    funC_String result;
    result.data = text;
    result.length = (long)strlen(text);
    return result;
}
`), text)
	case from == .String && to == .Slice:
		slice := lang.underlying(tree, target)
		name := temporary(generator, "funC_string_to_bytes_%s", mangled_name(generator, slice))
		return temporary(generator, "%s(%s)", helper(generator, name, temporary(generator, `static %s %s(funC_String text)
{{
    %s result;
    result.data = (unsigned char *)text.data;
    result.length = text.length;
    return result;
}}
`, c_type_name(generator, slice), name, c_type_name(generator, slice))), text)
	}
	return temporary(generator, "((%s)%s)", c_type_name(generator, target), text)
}

// the allocator argument at `index`, or the heap when there is none
allocator_argument :: proc(generator: ^Generator, arguments: []lang.Node_Id, index: int) -> string {
	if index < len(arguments) do return value(generator, arguments[index], true)
	return temporary(generator, "%s()", heap_allocator_helper(generator))
}

// the procedures the language provides
builtin_value :: proc(generator: ^Generator, call: lang.Node_Id) -> string {
	tree := generator.tree
	node := tree.nodes[call]
	name := lang.atom_text(tree, tree.nodes[node.slots[0]].atom)
	arguments := lang.list_items(tree, node.slots[1])
	// the type of the first argument, or what it points to for `append(&items, ...)`
	collection: lang.Type
	if len(arguments) > 0 && tree.nodes[arguments[0]].kind not_in lang.TYPE_ARGUMENT && name != "new" && name != "make" {
		collection = lang.underlying(tree, tree.types[arguments[0]])
		if tree.type_entries[collection].kind == .Pointer && lang.find_builtin(name).on_array {
			collection = lang.underlying(tree, tree.type_entries[collection].element)
		}
	}
	switch name {
	case "len":
		#partial switch tree.type_entries[collection].kind {
		case .Array, .Soa_Array:     return temporary(generator, "%dL", tree.type_entries[collection].count)
		case .Slice, .Dynamic_Array, .Map, .String: return temporary(generator, "%s.length", value(generator, arguments[0]))
		}
		return "0L"
	case "cap":
		return temporary(generator, "%s.capacity", value(generator, arguments[0]))
	case "new":
		pointer := tree.types[call]
		return temporary(generator, "((%s)%s(%s, sizeof(%s)))", c_type_name(generator, pointer), allocate_helper(generator), allocator_argument(generator, arguments, 1), c_type_name(generator, lang.type_element(tree, pointer)))
	case "make":
		made := lang.underlying(tree, tree.types[call])
		if tree.type_entries[made].kind == .Map {
			allocator := len(arguments) > 1 ? value(generator, arguments[1], true) : temporary(generator, "%s()", heap_allocator_helper(generator))
			return temporary(generator, "%s(%s)", map_function(generator, made, "make"), allocator)
		}
		if tree.type_entries[made].kind == .Dynamic_Array {
			// make([dynamic]T, capacity?, allocator?)
			capacity := len(arguments) > 1 && tree.types[arguments[1]] != lang.TYPE_ALLOCATOR ? value(generator, arguments[1], true) : "0L"
			last := len(arguments) - 1
			allocator := last > 0 && tree.types[arguments[last]] == lang.TYPE_ALLOCATOR ? value(generator, arguments[last], true) : temporary(generator, "%s()", heap_allocator_helper(generator))
			return temporary(generator, "%s(%s, %s)", make_dynamic_helper(generator, made), capacity, allocator)
		}
		return temporary(generator, "%s(%s, %s)", make_slice_helper(generator, made), value(generator, arguments[1], true), allocator_argument(generator, arguments, 2))
	case "free":
		return temporary(generator, "%s(%s, %s)", release_helper(generator), allocator_argument(generator, arguments, 1), value(generator, arguments[0], true))
	case "delete_key":
		pointed := lang.underlying(tree, lang.type_element(tree, lang.underlying(tree, tree.types[arguments[0]])))
		return temporary(generator, "%s(%s, %s)", map_function(generator, pointed, "remove"), value(generator, arguments[0], true), value(generator, arguments[1], true))
	case "delete":
		if tree.type_entries[collection].kind == .Map {
			return temporary(generator, "%s(&%s)", map_function(generator, collection, "delete"), value(generator, arguments[0]))
		}
		if tree.type_entries[collection].kind == .Dynamic_Array {
			return temporary(generator, "%s(%s.allocator, %s.data)", release_helper(generator), value(generator, arguments[0]), value(generator, arguments[0]))
		}
		return temporary(generator, "%s(%s, %s.data)", release_helper(generator), allocator_argument(generator, arguments, 1), value(generator, arguments[0]))
	case "append":
		// every value in turn: `append(&a, 1, 2)` is two appends joined by a comma
		parts := make([dynamic]string, 0, len(arguments), generator.temporary)
		for argument in arguments[1:] do append(&parts, temporary(generator, "%s(%s, %s)", append_helper(generator, collection), value(generator, arguments[0], true), value(generator, argument, true)))
		return temporary(generator, "(%s)", strings.join(parts[:], ", ", generator.temporary))
	case "reserve":
		return temporary(generator, "%s(%s, %s)", reserve_helper(generator, collection), value(generator, arguments[0], true), value(generator, arguments[1], true))
	case "resize":
		return temporary(generator, "%s(%s, %s)", resize_helper(generator, collection), value(generator, arguments[0], true), value(generator, arguments[1], true))
	case "inject_at":
		return temporary(generator, "%s(%s, %s, %s)", inject_helper(generator, collection), value(generator, arguments[0], true), value(generator, arguments[1], true), value(generator, arguments[2], true))
	case "ordered_remove", "unordered_remove":
		return temporary(generator, "%s(%s, %s)", remove_helper(generator, collection, name == "ordered_remove"), value(generator, arguments[0], true), value(generator, arguments[1], true))
	case "pop":
		return temporary(generator, "%s(%s)", pop_helper(generator, collection), value(generator, arguments[0], true))
	case "clear":
		if pointed := lang.underlying(tree, lang.type_element(tree, lang.underlying(tree, tree.types[arguments[0]]))); lang.type_kind(tree, pointed) == .Map {
			return temporary(generator, "%s(%s)", map_function(generator, pointed, "clear"), value(generator, arguments[0], true))
		}
		return temporary(generator, "(%s->length = 0)", value(generator, arguments[0]))
	case "heap_allocator":
		return temporary(generator, "%s()", heap_allocator_helper(generator))
	case "arena_allocator":
		return temporary(generator, "%s(%s)", arena_allocator_helper(generator), value(generator, arguments[0], true))
	case "arena_reset":
		return temporary(generator, "%s(%s)", arena_function_helper(generator, "funC_arena_reset", "    arena->used = 0;\n"), value(generator, arguments[0], true))
	case "arena_destroy":
		return temporary(generator, "%s(%s)", arena_function_helper(generator, "funC_arena_destroy", "    free(arena->base);\n    free(arena);\n"), value(generator, arguments[0], true))
	case "cast":
		return conversion_text(generator, value(generator, arguments[1]), tree.types[arguments[1]], tree.types[call])
	case "expect":
		text := arguments[0]
		message := len(arguments) == 2 ? lang.atom_text(tree, tree.nodes[arguments[1]].atom) : c_escaped(generator, source_text(generator, text))
		return temporary(generator, "%s(%s, %dL, \"%s\")", expect_helper(generator), value(generator, arguments[0], true), source_line(generator, call), message)
	case "expect_equal":
		type := lang.underlying_kind(tree, tree.types[arguments[0]])
		shown := lang.is_float(type) ? "double" : "long"
		helper_name := lang.is_float(type) ? "funC_expect_equal_double" : "funC_expect_equal_long"
		return temporary(generator, "%s((%s)(%s), (%s)(%s), %dL, \"%s == %s\")", expect_equal_helper(generator, helper_name, shown),
			shown, value(generator, arguments[0], true), shown, value(generator, arguments[1], true), source_line(generator, call),
			c_escaped(generator, source_text(generator, arguments[0])), c_escaped(generator, source_text(generator, arguments[1])))
	case "incl":
		return temporary(generator, "(*%s |= (1UL << %s))", value(generator, arguments[0]), value(generator, arguments[1]))
	case "excl":
		return temporary(generator, "(*%s &= ~(1UL << %s))", value(generator, arguments[0]), value(generator, arguments[1]))
	}
	return "0"
}

// the source text of a node, for a message that quotes it; empty when the tree has no source
source_text :: proc(generator: ^Generator, node: lang.Node_Id) -> string {
	tree := generator.tree
	start, end := int(tree.nodes[node].start), int(tree.nodes[node].end)
	if end > len(tree.source) || start >= end do return ""
	return tree.source[start:end]
}

source_line :: proc(generator: ^Generator, node: lang.Node_Id) -> int {
	line, _ := lang.line_column(generator.tree.source, generator.tree.nodes[node].start)
	return line
}

// text inside a C string: quotes, backslashes and line ends written out
c_escaped :: proc(generator: ^Generator, text: string) -> string {
	builder := strings.builder_make(generator.temporary)
	for character in text {
		switch character {
		case '"': strings.write_string(&builder, "\\\"")
		case '\\': strings.write_string(&builder, "\\\\")
		case '\n', '\r', '\t': strings.write_byte(&builder, ' ')
		case: strings.write_rune(&builder, character)
		}
	}
	return strings.to_string(builder)
}

// `funC_expect(ok, line, "what")`: a failed check is counted and said, and the test goes on
expect_helper :: proc(generator: ^Generator) -> string {
	helper(generator, "funC_failures", "static long funC_failures = 0;\n")
	return helper(generator, "funC_expect", `static void funC_expect(int ok, long line, const char *what)
{
    if (!ok) {
        funC_failures += 1;
        printf("  line %ld: expected %s\n", line, what);
    }
}
`)
}

expect_equal_helper :: proc(generator: ^Generator, name, shown: string) -> string {
	helper(generator, "funC_failures", "static long funC_failures = 0;\n")
	format := shown == "double" ? "%g" : "%ld"
	return helper(generator, name, fmt.aprintf(`static void %s(%s left, %s right, long line, const char *what)
{{
    if (left != right) {{
        funC_failures += 1;
        printf("  line %%ld: %%s, got %s and %s\n", line, what, left, right);
    }}
}}
`, name, shown, shown, format, format, allocator = generator.temporary))
}
