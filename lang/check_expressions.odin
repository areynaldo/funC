// Checking expressions: what each one evaluates to, and whether its operands fit.
// An integer or float literal has no type of its own until something expects one: `hint` is the type
// the context wants (the other operand, the variable being assigned), and a literal takes it
// if it's a number. `x: f32 = 1` and `x * 2` work without casts, like in Odin.
package lang

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

parse_integer :: proc(text: string) -> (i64, bool) {
	return strconv.parse_i64_maybe_prefixed(text)
}

// the biggest value each integer type holds, for literals
INTEGER_MAXIMUM := #partial [Type_Kind]i64 {
.I32 = 2147483647, .I16 = 32767, .I8 = 127, .I64 = max(i64),
.U8 = 255, .U16 = 65535, .U32 = 4294967295, .U64 = max(i64),
}

ARITHMETIC :: bit_set[Node_Kind] {
	.Add, .Subtract, .Multiply, .Divide, .Remainder, .BitOr, .BitXor, .BitAnd, .ShiftLeft, .ShiftRight,
}

// an expression whose value is used: an initializer, an argument, an operand
check_value :: proc(checker: ^Checker, expression: Node_Id, hint := TYPE_INVALID) -> Type {
	type := check_expression(checker, expression, hint)
	if type == TYPE_NONE {
		report(checker, .No_Value, expression, callee_name(checker.tree, Node_Id(checker.tree.nodes[expression].slots[0])))
		return TYPE_INVALID
	}
	return type
}

// any expression; a call to a procedure without a result gives None
check_expression :: proc(checker: ^Checker, expression: Node_Id, hint := TYPE_INVALID) -> Type {
	type := expression_type(checker, expression, hint)
	checker.tree.types[expression] = type
	return type
}

// a number written out, or made only of numbers written out: it takes whatever type is asked of it
is_untyped :: proc(checker: ^Checker, expression: Node_Id) -> bool {
	tree := checker.tree
	node := tree.nodes[expression]
	#partial switch node.kind {
	case .IntegerLiteral, .FloatLiteral:
		return true
	case .Negate:
		return is_untyped(checker, Node_Id(node.slots[0]))
	case .Identifier:
		symbol, found := lookup(checker, node.atom)
		return found && symbol.kind == .Constant && symbol.node != 0 && is_untyped(checker, Node_Id(tree.nodes[symbol.node].slots[0]))
	case .Add, .Subtract, .Multiply, .Divide, .Remainder:
		return is_untyped(checker, Node_Id(node.slots[0])) && is_untyped(checker, Node_Id(node.slots[1]))
	}
	return false
}

// whether C can compute it at compile time, like a `case` label: numbers, constants, enum members
is_constant :: proc(checker: ^Checker, expression: Node_Id) -> bool {
	tree := checker.tree
	node := tree.nodes[expression]
	#partial switch node.kind {
	case .IntegerLiteral:
		return true
	case .Identifier:
		symbol, found := lookup(checker, node.atom)
		return found && symbol.kind == .Constant
	case .Selector:
		base := tree.nodes[node.slots[0]]
		if base.kind != .Identifier do return false
		symbol, found := lookup(checker, base.atom)
		return found && symbol.kind == .Type_Name
	case .Negate, .BitNot:
		return is_constant(checker, Node_Id(node.slots[0]))
	}
	if node.kind in BINARY && node.kind != .In {
		return is_constant(checker, Node_Id(node.slots[0])) && is_constant(checker, Node_Id(node.slots[1]))
	}
	return false
}

@(private = "file")
expression_type :: proc(checker: ^Checker, expression: Node_Id, hint: Type) -> Type {
	tree := checker.tree
	node := tree.nodes[expression]
	operand := Node_Id(node.slots[0])
	#partial switch node.kind {
	case .IntegerLiteral:
		type := TYPE_I32
		if is_numeric(underlying_kind(tree, hint)) do type = hint
		text := atom_text(tree, node.atom)
		maximum := is_float(underlying_kind(tree, type)) ? max(i64) : INTEGER_MAXIMUM[underlying_kind(tree, type)]
		if value, ok := parse_integer(text); !ok || value > maximum {
			type_error(checker, expression, "`%s` is too big: %s goes up to %d", text, phrase(checker, type), maximum)
		}
		return type
	case .FloatLiteral:
		return is_float(underlying_kind(tree, hint)) ? hint : TYPE_F64
	case .StringLiteral:
		return underlying_kind(tree, hint) == .CString ? TYPE_CSTRING : TYPE_STRING
	case .CharLiteral:
		// a rune is an i32; asked for another integer, it is that one
		if _, ok := char_value(atom_text(tree, node.atom)); !ok do type_error(checker, expression, "this is not one character")
		return is_integer(underlying_kind(tree, hint)) ? hint : TYPE_I32
	case .Identifier:
		return identifier_type(checker, expression, hint)
	case .CallerName:
		type_error(checker, expression, "`%s is a name from the caller's scope, which only a #macro has", atom_text(tree, node.atom))
		return TYPE_INVALID
	case .Selector:
		return selector_type(checker, expression)
	case .FunctionCall:
		return check_call(checker, expression)
	case .Index:
		return index_type(checker, expression, false)
	case .SliceExpression:
		return slice_type(checker, expression)
	case .CompositeLiteral:
		return literal_type(checker, expression)
	case .OrReturn:
		return check_or_return(checker, expression)
	case .ProcedureLiteral:
		return check_procedure_literal(checker, expression)
	case .Dereference:
		pointer := check_value(checker, operand)
		if underlying_kind(tree, pointer) == .Pointer do return type_element(tree, underlying(tree, pointer))
		if pointer != TYPE_INVALID do type_error(checker, expression, "only a pointer can be dereferenced, not %s", phrase(checker, pointer))
		return TYPE_INVALID
	case .AddressOf:
		target := check_value(checker, operand)
		if target == TYPE_INVALID do return TYPE_INVALID
		if !is_place(checker, operand) {
			type_error(checker, expression, "only a variable, an element or a field has an address")
			return TYPE_INVALID
		}
		return intern_type(tree, .Pointer, target)
	case .Negate:
		type := check_value(checker, operand, hint)
		if !is_numeric(underlying_kind(tree, type)) && type != TYPE_INVALID {
			type_error(checker, expression, "negating needs a number, not %s", phrase(checker, type))
		}
		return type
	case .BitNot:
		type := check_value(checker, operand, hint)
		if kind := underlying_kind(tree, type); !is_integer(kind) && kind != .Bit_Set && type != TYPE_INVALID {
			type_error(checker, expression, "`~` needs an integer or a bit_set, not %s", phrase(checker, type))
		}
		return type
	case .Not:
		if type := check_value(checker, operand); !compatible(TYPE_BOOL, type) {
			type_error(checker, expression, "`not` needs a bool, not %s", phrase(checker, type))
		}
		return TYPE_BOOL
	}
	if node.kind in TYPE_ARGUMENT {
		type_error(checker, expression, "a type can't be used as a value here")
		return TYPE_INVALID
	}
	if node.kind in BINARY {
		left, right := check_operands(checker, operand, Node_Id(node.slots[1]), node.kind in ARITHMETIC ? hint : TYPE_INVALID)
		return arithmetic_type(checker, expression, node.kind, left, right)
	}
	return TYPE_INVALID
}

// both sides of an operator. A literal on one side takes the type of the other side
check_operands :: proc(checker: ^Checker, left, right: Node_Id, hint: Type) -> (Type, Type) {
	if is_untyped(checker, left) && !is_untyped(checker, right) {
		right_type := check_value(checker, right, hint)
		return check_value(checker, left, right_type), right_type
	}
	left_type := check_value(checker, left, hint)
	return left_type, check_value(checker, right, left_type)
}

// whether the operands of an operator fit it; gives the type of the result.
// The messages are in words, not symbols: every syntax spells the operators its own way
arithmetic_type :: proc(checker: ^Checker, expression: Node_Id, kind: Node_Kind, left, right: Type) -> Type {
	tree := checker.tree
	left_kind, right_kind := underlying_kind(tree, left), underlying_kind(tree, right)
	logical := kind == .And || kind == .Or
	comparison := kind == .Less || kind == .LessEqual || kind == .Greater || kind == .GreaterEqual
	result := left
	if comparison || kind == .Equal || kind == .NotEqual || kind == .In || logical do result = TYPE_BOOL
	if left == TYPE_INVALID || right == TYPE_INVALID do return result

	operation: string
	ok: bool
	#partial switch kind {
	case .Add, .Multiply, .Divide:
		operation, ok = kind == .Add ? "adding" : kind == .Multiply ? "multiplying" : "dividing", is_numeric(left_kind)
	case .Subtract:
		operation, ok = "subtracting", is_numeric(left_kind) || left_kind == .Bit_Set
	case .Remainder:
		operation, ok = "taking a remainder", is_integer(left_kind)
	case .BitAnd, .BitOr, .BitXor:
		operation, ok = "combining bits", is_integer(left_kind) || left_kind == .Bit_Set
	case .ShiftLeft, .ShiftRight:
		operation, ok = "shifting", is_integer(left_kind) && is_integer(right_kind)
		if ok do return left
	case .Less, .LessEqual, .Greater, .GreaterEqual:
		operation, ok = "comparing order", is_numeric(left_kind) || left_kind == .Enum || left_kind == .String
	case .And, .Or:
		operation, ok = "`and`", left == TYPE_BOOL
		if kind == .Or do operation = "`or`"
	case .In:
		if right_kind == .Map {
			if key := Type(tree.type_entries[underlying(tree, right)].count); !compatible(key, left) {
				type_error(checker, expression, "this map is keyed by %s, not %s", phrase(checker, key), phrase(checker, left))
			}
			return TYPE_BOOL
		}
		if left_kind != .Enum || right_kind != .Bit_Set || type_element(tree, underlying(tree, right)) != left {
			type_error(checker, expression, "`in` needs a member and the bit_set of its enum, got %s and %s", phrase(checker, left), phrase(checker, right))
		}
		return TYPE_BOOL
	case .Equal, .NotEqual:
		return equality_type(checker, expression, left, right)
	}
	if (kind == .Divide || kind == .Remainder) && is_integer(left_kind) {
		divisor := tree.nodes[Node_Id(tree.nodes[expression].slots[1])]
		if divisor.kind == .IntegerLiteral && atom_text(tree, divisor.atom) == "0" do type_error(checker, expression, "dividing by zero")
	}
	if !ok || left != right {
		want := ok ? left : logical ? TYPE_BOOL : TYPE_I32
		type_error(checker, expression, "%s needs two `%s` values, got %s and %s", operation, type_text(tree, want), phrase(checker, left), phrase(checker, right))
	}
	return result
}

// `==`: the same type, or `nil` against something that can be nil; and a type that can be compared
equality_type :: proc(checker: ^Checker, expression: Node_Id, left, right: Type) -> Type {
	tree := checker.tree
	can_be_nil :: proc(tree: ^Tree, type: Type) -> bool {
		kind := underlying_kind(tree, type)
		return kind == .Pointer || kind == .CString || kind == .RawPtr || kind == .Procedure || kind == .Slice || kind == .Dynamic_Array
	}
	switch {
	case left == TYPE_NIL && right == TYPE_NIL:
	case left == TYPE_NIL && can_be_nil(tree, right), right == TYPE_NIL && can_be_nil(tree, left):
	case left != right:
		type_error(checker, expression, "comparing needs two values of the same type, got %s and %s", phrase(checker, left), phrase(checker, right))
	case:
		#partial switch underlying_kind(tree, left) {
		case .Array, .Soa_Array, .Slice, .Dynamic_Array, .Allocator, .Context, .Struct, .Union:
			type_error(checker, expression, "%s can't be compared: compare its parts", phrase(checker, left))
		}
	}
	return TYPE_BOOL
}

identifier_type :: proc(checker: ^Checker, expression: Node_Id, hint: Type) -> Type {
	tree := checker.tree
	name := atom_text(tree, tree.nodes[expression].atom)
	symbol, found := lookup(checker, tree.nodes[expression].atom)
	switch {
	case !found:
		undefined_name(checker, expression, name)
	case symbol.kind == .Package:
		report(checker, .Not_A_Value, expression, name, "a package")
	case symbol.kind == .Type_Name:
		report(checker, .Not_A_Value, expression, name, "a type")
	case symbol.kind == .Procedure:
		if is_generic(tree, symbol.node) {
			type_error(checker, expression, "`%s` is generic: call it, it can't be used as a value", name)
			break
		}
		return procedure_value_type(checker, symbol.node)
	case symbol.kind == .Constant && symbol.node != 0 && is_untyped(checker, expression):
		// `N :: 5` is a number until it's used: `x: f32 = N`
		if is_numeric(underlying_kind(tree, hint)) && (is_float(underlying_kind(tree, hint)) || symbol.type == TYPE_I32) do return hint
		return symbol.type
	case:
		return symbol.type
	}
	return TYPE_INVALID
}

// `Color.Red`: the member of an enum, whose type is the enum's
enum_member_type :: proc(checker: ^Checker, selector: Node_Id, named: Type) -> Type {
	tree := checker.tree
	base := Node_Id(tree.nodes[selector].slots[0])
	name := atom_text(tree, tree.nodes[selector].atom)
	if type_kind(tree, named) != .Enum {
		type_error(checker, base, "`%s` is a type: only an enum has members", callee_name(tree, base))
	} else if _, has_member := find_member(tree, named, name); !has_member {
		diagnostic := type_error(checker, selector, "enum `%s` has no member `%s`", type_name(tree, named), name)
		diagnostic.label = "no such member"
		suggest_similar(checker, diagnostic, "member", name, member_names(checker, named))
	}
	tree.types[base] = named
	return named
}

// `rl.Color` where it's a type: a Selector whose base is a package and whose name is one of its types
qualified_type_of :: proc(checker: ^Checker, selector: Node_Id) -> (type: Type, ok: bool) {
	tree := checker.tree
	node := tree.nodes[selector]
	package_symbol := package_named(checker, Node_Id(node.slots[0])) or_return
	member, found := lookup_in_package(checker, package_symbol.name, node.atom)
	if !found || member.kind != .Type_Name do return TYPE_INVALID, false
	return named_type(checker, member), true
}

// `fmt.println` as a value, `Color.Red`, or a field: `point.x`, `pointer.x`, `points[i].x`
selector_type :: proc(checker: ^Checker, selector: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[selector]
	base := Node_Id(node.slots[0])
	name := atom_text(tree, node.atom)
	base_node := tree.nodes[base]
	if base_node.kind == .Identifier {
		if symbol, found := lookup(checker, base_node.atom); found {
			#partial switch symbol.kind {
			case .Package:
				if declaration, found := file_member(checker, selector, symbol); found {
					if declaration.kind == .Type_Name {
						report(checker, .Not_A_Value, selector, selector_name(tree, selector), "a type")
						return TYPE_INVALID
					}
					tree.calls[selector] = {.Member, declaration.node}
					if declaration.kind == .Procedure do return procedure_value_type(checker, declaration.node)
					return declaration.type
				}
				if member, ok := package_member(checker, selector, symbol); ok && member != nil {
					report(checker, .Not_A_Value, selector, selector_name(tree, selector), "a procedure")
				}
				return TYPE_INVALID
			case .Type_Name:
				return enum_member_type(checker, selector, named_type(checker, symbol))
			}
		}
	} else if base_node.kind == .Selector {
		// `rl.KeyboardKey.SPACE`: the enum is a member of a package
		if named, is_type := qualified_type_of(checker, base); is_type do return enum_member_type(checker, selector, named)
	}
	base_type := tree.nodes[base].kind == .Index ? index_type(checker, base, true) : check_value(checker, base)
	tree.types[base] = base_type
	if underlying_kind(tree, base_type) == .Context {
		for field in CONTEXT_FIELDS do if field.name == name do return field.type
		diagnostic := type_error(checker, selector, "`context` has no field `%s`", name)
		diagnostic.label = "no such field"
		names := make([]string, len(CONTEXT_FIELDS), checker.temporary)
		for field, index in CONTEXT_FIELDS do names[index] = field.name
		suggest_similar(checker, diagnostic, "field", name, names)
		return TYPE_INVALID
	}
	struct_type := underlying(tree, base_type)
	if type_kind(tree, struct_type) == .Pointer do struct_type = underlying(tree, type_element(tree, struct_type)) // `pointer.x` goes through it
	if type_kind(tree, struct_type) == .Struct {
		if field, found := find_member(tree, struct_type, name); found do return tree.types[field]
		diagnostic := type_error(checker, selector, "`%s` has no field `%s`", type_name(tree, struct_type), name)
		diagnostic.label = "no such field"
		suggest_similar(checker, diagnostic, "field", name, member_names(checker, struct_type))
	} else if base_type != TYPE_INVALID {
		if tree.nodes[base].kind == .Identifier do report(checker, .Not_A_Package, base, callee_name(tree, base))
		else do type_error(checker, selector, "%s has no fields", phrase(checker, base_type))
	}
	return TYPE_INVALID
}

// `base[index]`; an `#soa` element is only allowed where its fields are what's wanted
index_type :: proc(checker: ^Checker, expression: Node_Id, allow_soa: bool) -> Type {
	tree := checker.tree
	node := tree.nodes[expression]
	base, index := Node_Id(node.slots[0]), Node_Id(node.slots[1])
	collection := check_value(checker, base)
	entry := tree.type_entries[underlying(tree, collection)]
	if entry.kind == .Map {
		key := Type(entry.count)
		position := check_value(checker, index, key)
		if !assignable(checker, key, index, position) {
			type_error(checker, index, "this map is keyed by %s, not %s", phrase(checker, key), phrase(checker, position))
		}
		return entry.element
	}
	position := check_value(checker, index, TYPE_I32)
	if !is_integer(underlying_kind(tree, position)) && position != TYPE_INVALID {
		type_error(checker, index, "an index must be an integer, not %s", phrase(checker, position))
	}
	#partial switch entry.kind {
	case .Array, .Soa_Array:
		if value, ok := constant_integer(checker, index); ok && (value < 0 || value >= i64(entry.count)) {
			type_error(checker, index, "index %d is out of range: `%s` has %d elements", value, callee_name(tree, base), entry.count)
		}
		if entry.kind == .Soa_Array && !allow_soa {
			type_error(checker, expression, "an `#soa` element is used through its fields, like `%s[i].x`", callee_name(tree, base))
			return TYPE_INVALID
		}
		return entry.element
	case .Slice, .Dynamic_Array:
		return entry.element
	case .Map:
		return entry.element
	case .String: // its bytes
		return Type(Type_Kind.U8)
	case .Invalid:
	case:
		type_error(checker, expression, "%s can't be indexed", phrase(checker, collection))
	}
	return TYPE_INVALID
}

// the names of a struct's fields or an enum's members
member_names :: proc(checker: ^Checker, type: Type) -> []string {
	members := type_members(checker.tree, type)
	names := make([]string, len(members), checker.temporary)
	for member, index in members do names[index] = atom_text(checker.tree, checker.tree.nodes[member].atom)
	return names
}

// `array[low:high]`: a slice of the array, which must be a variable because the slice points into it
slice_type :: proc(checker: ^Checker, expression: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[expression]
	base := Node_Id(node.slots[0])
	collection := check_value(checker, base)
	for bound in node.slots[1:] do if bound != 0 {
		if type := check_value(checker, Node_Id(bound), TYPE_I32); !is_integer(underlying_kind(tree, type)) && type != TYPE_INVALID {
			type_error(checker, Node_Id(bound), "a slice bound must be an integer, not %s", phrase(checker, type))
		}
	}
	entry := tree.type_entries[underlying(tree, collection)]
	#partial switch entry.kind {
	case .Array:
		if !is_place(checker, base) {
			type_error(checker, base, "a slice of an array points into it, so the array must be a variable")
			return TYPE_INVALID
		}
		return intern_type(tree, .Slice, entry.element)
	case .Slice:
		return collection
	case .Dynamic_Array: // points into the array's memory, which moves when the array grows
		return intern_type(tree, .Slice, entry.element)
	case .String: // a string is its bytes and how many there are: a part of one is a string
		return TYPE_STRING
	case .Invalid:
	case:
		type_error(checker, expression, "%s can't be sliced", phrase(checker, collection))
	}
	return TYPE_INVALID
}

// `Point{1, 2}`, `[3]int{1, 2, 3}`, `Flags{Flag.A, Flag.B}`: what's left out is zero
literal_type :: proc(checker: ^Checker, expression: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[expression]
	type := resolve_type(checker, Node_Id(node.slots[0]))
	elements := list_items(tree, node.slots[1])
	entry := tree.type_entries[underlying(tree, type)]
	#partial switch entry.kind {
	case .Struct, .Array, .Bit_Set:
		fields := entry.kind == .Struct ? type_members(tree, underlying(tree, type)) : nil
		limit := entry.kind == .Struct ? len(fields) : entry.kind == .Array ? int(entry.count) : len(elements)
		if len(elements) > limit {
			type_error(checker, expression, "too many values: %s holds %d", phrase(checker, type), limit)
		}
		set := make([]bool, len(fields), checker.temporary)
		for element, index in elements {
			want := entry.element
			named := tree.nodes[element].kind == .FieldInit
			if entry.kind == .Struct {
				field := literal_field(tree, fields, element, index)
				want = TYPE_INVALID
				switch {
				case field < 0:
					type_error(checker, element, "%s has no field `%s`", phrase(checker, type), atom_text(tree, tree.nodes[element].atom))
				case field >= len(fields): // too many values: already reported
				case set[field]:
					type_error(checker, element, "the field `%s` is set twice", atom_text(tree, tree.nodes[fields[field]].atom))
				case:
					set[field] = true
					want = tree.types[fields[field]]
				}
			} else if named {
				type_error(checker, element, "only a struct has fields to name, not %s", phrase(checker, type))
			}
			value := literal_element_value(tree, element)
			have := check_value(checker, value, want)
			if !assignable(checker, want, value, have) {
				type_error(checker, value, "value %d is %s, but %s needs %s", index + 1, phrase(checker, have), phrase(checker, type), phrase(checker, want))
			}
		}
	case .Slice, .Dynamic_Array:
		for element, index in elements {
			if tree.nodes[element].kind == .FieldInit do type_error(checker, element, "only a struct has fields to name, not %s", phrase(checker, type))
			element := literal_element_value(tree, element)
			have := check_value(checker, element, entry.element)
			if !assignable(checker, entry.element, element, have) {
				type_error(checker, element, "value %d is %s, but %s needs %s", index + 1, phrase(checker, have), phrase(checker, type), phrase(checker, entry.element))
			}
		}
	case .Invalid:
		for element in elements do check_value(checker, literal_element_value(tree, element))
	case:
		type_error(checker, expression, "%s can't be written as a literal", phrase(checker, type))
	}
	return type
}

// ---- calls ----

check_call :: proc(checker: ^Checker, call: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[call]
	callee := Node_Id(node.slots[0])
	arguments := list_items(tree, node.slots[1])
	callee_node := tree.nodes[callee]
	if callee_node.kind == .Identifier {
		name := atom_text(tree, callee_node.atom)
		symbol, found := lookup(checker, callee_node.atom)
		switch {
		case found && symbol.kind == .Procedure:
			return check_procedure_call(checker, call, symbol.node)
		case found && symbol.kind == .Type_Name && symbol.node != 0 && is_generic_record(tree, symbol.node):
			check_each_argument(checker, arguments)
			type_error(checker, callee, "`%s` is a generic type: it is written where a type is, like `%s(...){{...}}`", name, name)
			return TYPE_INVALID
		case found && symbol.kind == .Type_Name:
			return check_conversion(checker, call, named_type(checker, symbol))
		case found && symbol.kind == .Package:
			check_each_argument(checker, arguments)
			report(checker, .Not_Callable, callee, name, "a package")
			return TYPE_INVALID
		case found: // a variable that may hold a procedure
		case:
			if primitive, is_primitive := primitive_type(name); is_primitive do return check_conversion(checker, call, primitive)
			if find_builtin(name) != nil do return check_builtin(checker, call, name)
			check_each_argument(checker, arguments)
			undefined_name(checker, callee, name)
			return TYPE_INVALID
		}
	} else if callee_node.kind == .Selector {
		if base := tree.nodes[callee_node.slots[0]]; base.kind == .Identifier {
			if symbol, found := lookup(checker, base.atom); found && symbol.kind == .Package {
				if declaration, is_file_member := file_member(checker, callee, symbol); is_file_member {
					switch declaration.kind {
					case .Procedure:
						tree.calls[callee] = {.Member, declaration.node}
						return check_procedure_call(checker, call, declaration.node)
					case .Type_Name: // `rl.Color(x)`
						return check_conversion(checker, call, named_type(checker, declaration))
					case .Constant, .Variable, .Package: // a value that may hold a procedure
						return check_value_call(checker, call)
					}
				}
				return check_package_call(checker, call, symbol)
			}
		}
	}
	return check_value_call(checker, call)
}

check_each_argument :: proc(checker: ^Checker, arguments: []Node_Id) -> []Type {
	types := make([]Type, len(arguments), checker.temporary)
	for argument, index in arguments do types[index] = check_value(checker, argument)
	return types
}

argument_count_error :: proc(checker: ^Checker, call: Node_Id, name: string, least, most, given: int) {
	diagnostic := report(checker, .Argument_Count, call, name)
	diagnostic.numbers = {i32(least), i32(most), i32(given)}
}

// arguments against parameter types; an argument is checked with its parameter's type as the hint
check_arguments :: proc(checker: ^Checker, call: Node_Id, name: string, parameters: []Type, arguments: []Node_Id) {
	if len(arguments) != len(parameters) {
		check_each_argument(checker, arguments)
		argument_count_error(checker, call, name, len(parameters), len(parameters), len(arguments))
		return
	}
	for argument, index in arguments {
		have := check_value(checker, argument, parameters[index])
		if !assignable(checker, parameters[index], argument, have) {
			mismatch(checker, argument, parameters[index], have, "argument %d of `%s` is %s", index + 1, name, phrase(checker, parameters[index]))
		}
	}
}

// does the procedure's last parameter say `..T`
is_variadic :: proc(tree: ^Tree, procedure: Node_Id) -> bool {
	parameters := list_items(tree, tree.nodes[procedure].slots[0])
	return len(parameters) > 0 && tree.nodes[tree.nodes[parameters[len(parameters) - 1]].slots[0]].kind == .VariadicType
}

// the arguments of a call to `proc(a: int, rest: ..string)`: the fixed ones as usual, then any number that each fit the element
check_variadic_arguments :: proc(checker: ^Checker, call: Node_Id, name: string, parameters: []Type, arguments: []Node_Id) {
	tree := checker.tree
	fixed := len(parameters) - 1
	if len(arguments) < fixed {
		check_each_argument(checker, arguments)
		argument_count_error(checker, call, name, fixed, -1, len(arguments))
		return
	}
	for argument, index in arguments {
		want := index < fixed ? parameters[index] : type_element(tree, parameters[fixed])
		have := check_value(checker, argument, want)
		if !assignable(checker, want, argument, have) {
			mismatch(checker, argument, want, have, "argument %d of `%s` is %s", index + 1, name, phrase(checker, want))
		}
	}
}

check_procedure_call :: proc(checker: ^Checker, call, procedure: Node_Id) -> Type {
	tree := checker.tree
	if is_generic(tree, procedure) do return check_generic_call(checker, call, procedure)
	parameters := list_items(tree, tree.nodes[procedure].slots[0])
	types := make([]Type, len(parameters), checker.temporary)
	for parameter, index in parameters do types[index] = tree.types[parameter]
	name := atom_text(tree, tree.nodes[procedure].atom)
	if is_variadic(tree, procedure) do check_variadic_arguments(checker, call, name, types, list_items(tree, tree.nodes[call].slots[1]))
	else if .C_Vararg in tree.nodes[procedure].flags do check_c_vararg_arguments(checker, call, name, types, list_items(tree, tree.nodes[call].slots[1]))
	else do check_arguments(checker, call, name, types, list_items(tree, tree.nodes[call].slots[1]))
	tree.calls[call] = {.Procedure, procedure}
	return tree.types[procedure]
}

// The arguments of a call to a `#c_vararg` procedure: the named ones as usual, then any number of values C can take
// in its `...`. There is no type to check them against, so each is checked on its own: a string literal is the
// `cstring` C wants, and what has no C spelling as one value (a funC string, a slice, an array) is refused
check_c_vararg_arguments :: proc(checker: ^Checker, call: Node_Id, name: string, parameters: []Type, arguments: []Node_Id) {
	tree := checker.tree
	if len(arguments) < len(parameters) {
		check_each_argument(checker, arguments)
		argument_count_error(checker, call, name, len(parameters), -1, len(arguments))
		return
	}
	for argument, index in arguments {
		if index < len(parameters) {
			have := check_value(checker, argument, parameters[index])
			if !assignable(checker, parameters[index], argument, have) {
				mismatch(checker, argument, parameters[index], have, "argument %d of `%s` is %s", index + 1, name, phrase(checker, parameters[index]))
			}
			continue
		}
		hint := tree.nodes[argument].kind == .StringLiteral ? TYPE_CSTRING : TYPE_INVALID
		have := check_value(checker, argument, hint)
		#partial switch underlying_kind(tree, have) {
		case .Invalid, .Bool, .I8 ..= .F64, .CString, .RawPtr, .Pointer, .Enum, .Nil:
		case:
			type_error(checker, argument, "C can't take %s as one of the `...` arguments of `%s`: use a number, a bool, a pointer or a `cstring`", phrase(checker, have), name)
		}
	}
}

// a call through a value: a variable, a field or an element that holds a procedure
check_value_call :: proc(checker: ^Checker, call: Node_Id) -> Type {
	tree := checker.tree
	callee := Node_Id(tree.nodes[call].slots[0])
	arguments := list_items(tree, tree.nodes[call].slots[1])
	callee_type := check_expression(checker, callee)
	#partial switch underlying_kind(tree, callee_type) {
	case .Procedure:
		procedure := underlying(tree, callee_type)
		check_arguments(checker, call, callee_name(tree, callee), procedure_parameters(tree, procedure), arguments)
		return type_element(tree, procedure)
	case .Invalid:
		check_each_argument(checker, arguments)
	case:
		check_each_argument(checker, arguments)
		if tree.nodes[callee].kind == .Identifier do report(checker, .Not_Callable, callee, callee_name(tree, callee), "a variable")
		else do type_error(checker, callee, "%s can't be called", phrase(checker, callee_type))
	}
	return TYPE_INVALID
}

// `fmt.println(...)`: the member must exist, take that many arguments, and the arguments must be printable
check_package_call :: proc(checker: ^Checker, call: Node_Id, package_symbol: Symbol) -> Type {
	tree := checker.tree
	callee := Node_Id(tree.nodes[call].slots[0])
	arguments := list_items(tree, tree.nodes[call].slots[1])
	types := check_each_argument(checker, arguments)
	member, ok := package_member(checker, callee, package_symbol)
	if !ok || member == nil do return TYPE_INVALID
	if given := len(arguments); i32(given) < member.least || (member.most >= 0 && i32(given) > member.most) {
		argument_count_error(checker, call, selector_name(tree, callee), int(member.least), int(member.most), given)
	}
	for type, index in types {
		#partial switch underlying_kind(tree, type) {
		case .Array, .Soa_Array, .Slice, .Dynamic_Array, .Allocator, .Context, .Procedure, .Struct, .Union, .Distinct:
			type_error(checker, arguments[index], "`%s` can't print %s", selector_name(tree, callee), phrase(checker, type))
		}
	}
	return member.result
}

// `rl.InitWindow`, or `strings.contains` where `strings` is a package written in funC. The declarations of a
// package that came with a name (tree.packages) are found by it; a `core:` package puts `name_` in front of
// each, so that two of them can have a `contains` each
file_member :: proc(checker: ^Checker, selector: Node_Id, package_symbol: Symbol) -> (declaration: Symbol, found: bool) {
	tree := checker.tree
	path := atom_text(tree, tree.nodes[package_symbol.node].atom)
	if find_package(path) != nil do return {}, false
	member_name := atom_text(tree, tree.nodes[selector].atom)
	// a name that was never written has no atom, and so no declaration
	if atom, written := tree.atoms.lookup[member_name]; written {
		if declaration, found = lookup_in_package(checker, package_symbol.name, atom); found do return
	}
	prefixed := strings.concatenate({package_alias(path), "_", member_name}, checker.temporary)
	atom := tree.atoms.lookup[prefixed] or_return
	declaration, found = lookup(checker, atom)
	return declaration, found && (declaration.kind == .Procedure || declaration.kind == .Constant)
}

// `fmt.println`: ok = false when something was reported; member = nil when the package's contents are unknown
package_member :: proc(checker: ^Checker, selector: Node_Id, package_symbol: Symbol) -> (member: ^Package_Member, ok: bool) {
	tree := checker.tree
	known := find_package(atom_text(tree, tree.nodes[package_symbol.node].atom))
	if known == nil && package_symbol.resolved {
		unknown_member(checker, selector, package_symbol, tree.nodes[selector].atom)
		return nil, false
	}
	if known == nil do return nil, true // already reported at the import
	member_name := atom_text(tree, tree.nodes[selector].atom)
	for &candidate in known.members do if candidate.name == member_name do return &candidate, true
	diagnostic := report(checker, .Unknown_Member, selector, atom_text(tree, package_symbol.name), member_name)
	diagnostic.label = "not found in this package"
	names := make([]string, len(known.members), checker.temporary)
	for candidate, index in known.members do names[index] = candidate.name
	suggest_similar(checker, diagnostic, "member", member_name, names)
	return nil, false
}

// `f32(x)`, `Meters(3)`, `int(color)`
check_conversion :: proc(checker: ^Checker, call: Node_Id, target: Type) -> Type {
	tree := checker.tree
	arguments := list_items(tree, tree.nodes[call].slots[1])
	if len(arguments) != 1 {
		check_each_argument(checker, arguments)
		argument_count_error(checker, call, type_text(tree, target), 1, 1, len(arguments))
		return target
	}
	have := check_value(checker, arguments[0])
	if !conversion_allowed(tree, have, target) do type_error(checker, arguments[0], "can't convert %s to %s", phrase(checker, have), phrase(checker, target))
	tree.calls[call] = {.Conversion, 0}
	return target
}

// an argument that must be an allocator, like the last one of `new(T, allocator)`
check_allocator :: proc(checker: ^Checker, argument: Node_Id) {
	if have := check_value(checker, argument); have != TYPE_ALLOCATOR && have != TYPE_INVALID {
		type_error(checker, argument, "an `Allocator` is expected here, not %s", phrase(checker, have))
	}
}

// `&numbers` for `append`, `pop` and `clear`: the dynamic array's type, or invalid
check_dynamic_pointer :: proc(checker: ^Checker, argument: Node_Id, name: string) -> Type {
	tree := checker.tree
	type := check_value(checker, argument)
	array := pointee(tree, type)
	if type_kind(tree, array) != .Dynamic_Array {
		if type != TYPE_INVALID do type_error(checker, argument, "`%s` takes a pointer to a dynamic array, like `&numbers`", name)
		return TYPE_INVALID
	}
	return array
}

// the procedures the language provides
check_builtin :: proc(checker: ^Checker, call: Node_Id, name: string) -> Type {
	tree := checker.tree
	arguments := list_items(tree, tree.nodes[call].slots[1])
	tree.calls[call] = {.Builtin, 0}
	builtin := find_builtin(name)
	if len(arguments) < builtin.least || (builtin.most >= 0 && len(arguments) > builtin.most) {
		for argument in arguments do if tree.nodes[argument].kind not_in TYPE_ARGUMENT do check_value(checker, argument)
		argument_count_error(checker, call, name, builtin.least, builtin.most, len(arguments))
		return name == "len" || name == "cap" ? TYPE_I32 : TYPE_INVALID
	}
	if name == "heap_allocator" do return TYPE_ALLOCATOR
	first := arguments[0]
	switch name {
	case "new":
		if len(arguments) == 2 do check_allocator(checker, arguments[1])
		return intern_type(tree, .Pointer, resolve_type_argument(checker, first))
	case "make":
		return check_make(checker, first, arguments[1:])
	case "arena_allocator":
		if count := check_value(checker, first, TYPE_I32); !is_integer(underlying_kind(tree, count)) && count != TYPE_INVALID {
			type_error(checker, first, "the size of an arena is an integer, not %s", phrase(checker, count))
		}
		return TYPE_ALLOCATOR
	case "arena_reset", "arena_destroy":
		check_allocator(checker, first)
		return TYPE_NONE
	case "append", "pop", "clear", "reserve", "resize", "inject_at", "ordered_remove", "unordered_remove":
		return check_array_builtin(checker, name, arguments)
	case "cast":
		// `cast(^i32, p)`: the conversion `T(x)` for a type that is not a name
		target := resolve_type_argument(checker, first)
		have := check_value(checker, arguments[1])
		if !conversion_allowed(tree, have, target) do type_error(checker, arguments[1], "can't convert %s to %s", phrase(checker, have), phrase(checker, target))
		return target
	case "expect":
		expect_bool(checker, first, "what `expect` checks")
		if len(arguments) == 2 && tree.nodes[arguments[1]].kind != .StringLiteral do type_error(checker, arguments[1], "the message of `expect` is a string")
		return TYPE_NONE
	}
	return check_inspecting_builtin(checker, name, arguments)
}

// `append`, `pop`, `clear`, `reserve`, `resize`, `inject_at`, `ordered_remove`, `unordered_remove`: the first argument is
// a pointer to a dynamic array
check_array_builtin :: proc(checker: ^Checker, name: string, arguments: []Node_Id) -> Type {
	tree := checker.tree
	first := arguments[0]
	if name == "clear" {
		// a map is emptied too
		if type_kind(tree, pointee(tree, check_value(checker, first))) == .Map do return TYPE_NONE
	}
	array := check_dynamic_pointer(checker, first, name)
	element := type_element(tree, array)
	// `reserve(&a, n)`, `ordered_remove(&a, i)`: a count or an index, an integer
	if name != "append" && name != "pop" && name != "clear" {
		if have := check_value(checker, arguments[1], TYPE_I32); !is_integer(underlying_kind(tree, have)) && have != TYPE_INVALID {
			type_error(checker, arguments[1], "`%s` takes an integer here, not %s", name, phrase(checker, have))
		}
	}
	// the values `append` adds, or the one `inject_at` puts at an index
	values := name == "append" ? arguments[1:] : name == "inject_at" ? arguments[2:] : nil
	for value in values {
		have := check_value(checker, value, element)
		if !assignable(checker, element, value, have) {
			type_error(checker, value, "this dynamic array holds `%s`, not %s", type_text(tree, element), phrase(checker, have))
		}
	}
	return name == "pop" ? element : TYPE_NONE
}

// `len`, `cap`, `free`, `delete`, `delete_key`, `incl`, `excl`, `expect_equal`: the first argument's type says what is allowed
check_inspecting_builtin :: proc(checker: ^Checker, name: string, arguments: []Node_Id) -> Type {
	tree := checker.tree
	first := arguments[0]
	type := check_value(checker, first)
	kind := underlying_kind(tree, type)
	switch name {
	case "expect_equal":
		other := check_value(checker, arguments[1], type)
		if !is_numeric(kind) && kind != .Bool && kind != .Enum && kind != .Invalid {
			type_error(checker, first, "`expect_equal` compares numbers, bools and enums, not %s: use `expect(a == b)`", phrase(checker, type))
		} else if other != type && other != TYPE_INVALID && type != TYPE_INVALID {
			type_error(checker, arguments[1], "`expect_equal` needs two values of the same type, got %s and %s", phrase(checker, type), phrase(checker, other))
		}
	case "len":
		#partial switch kind {
		case .Array, .Soa_Array, .Slice, .Dynamic_Array, .Map, .String, .Invalid:
		case: type_error(checker, first, "%s has no length", phrase(checker, type))
		}
		return TYPE_I32
	case "cap":
		if kind != .Dynamic_Array && kind != .Invalid do type_error(checker, first, "only a dynamic array has a capacity, not %s", phrase(checker, type))
		return TYPE_I32
	case "free":
		if kind != .Pointer && kind != .Invalid do type_error(checker, first, "`free` takes a pointer, not %s", phrase(checker, type))
		if len(arguments) == 2 do check_allocator(checker, arguments[1])
	case "delete":
		if kind != .Slice && kind != .Dynamic_Array && kind != .Map && kind != .Invalid {
			type_error(checker, first, "`delete` takes a slice, a dynamic array or a map, not %s", phrase(checker, type))
		}
		if len(arguments) == 2 {
			if kind == .Dynamic_Array || kind == .Map do type_error(checker, arguments[1], "a dynamic array remembers the allocator it was made with")
			else do check_allocator(checker, arguments[1])
		}
	case "delete_key":
		map_type := pointee(tree, type)
		if type_kind(tree, map_type) != .Map {
			if type != TYPE_INVALID do type_error(checker, first, "`delete_key` takes a pointer to a map, like `&scores`")
			check_value(checker, arguments[1])
			break
		}
		key := Type(tree.type_entries[map_type].count)
		if have := check_value(checker, arguments[1], key); !assignable(checker, key, arguments[1], have) {
			type_error(checker, arguments[1], "this map is keyed by %s, not %s", phrase(checker, key), phrase(checker, have))
		}
	case "incl", "excl":
		set := pointee(tree, type)
		if type_kind(tree, set) != .Bit_Set {
			if type != TYPE_INVALID do type_error(checker, first, "`%s` takes a pointer to a bit_set, like `&flags`", name)
			check_value(checker, arguments[1])
			break
		}
		member := type_element(tree, set)
		if have := check_value(checker, arguments[1], member); have != member && have != TYPE_INVALID {
			type_error(checker, arguments[1], "this bit_set holds `%s`, not %s", type_text(tree, member), phrase(checker, have))
		}
	}
	return TYPE_NONE
}

// `make([]int, length)`, `make([dynamic]int)`, `make([dynamic]int, capacity)`: each may end with an allocator
check_make :: proc(checker: ^Checker, type_argument: Node_Id, rest: []Node_Id) -> Type {
	tree := checker.tree
	type := resolve_type_argument(checker, type_argument)
	kind := type_kind(tree, type)
	if kind == .Map {
		// `make(map[string]int)`, with an allocator if it is not the heap
		for argument in rest {
			if have := check_value(checker, argument); have != TYPE_ALLOCATOR && have != TYPE_INVALID {
				type_error(checker, argument, "the only thing a map is made with is an allocator, not %s", phrase(checker, have))
			}
		}
		return type
	}
	if kind != .Slice && kind != .Dynamic_Array && type != TYPE_INVALID {
		type_error(checker, type_argument, "`make` builds a slice, a dynamic array or a map, like `make([]int, 8)`, not %s", phrase(checker, type))
		type = TYPE_INVALID
	}
	if kind == .Slice && len(rest) == 0 && type != TYPE_INVALID {
		type_error(checker, type_argument, "`make` needs the length of the slice, like `make([]int, 8)`")
	}
	for argument, index in rest {
		have := check_value(checker, argument, TYPE_I32)
		is_count := index == 0 && is_integer(underlying_kind(tree, have))
		is_allocator := index == len(rest) - 1 && have == TYPE_ALLOCATOR && (kind != .Slice || index > 0)
		if !is_count && !is_allocator && have != TYPE_INVALID {
			what := kind == .Slice ? "length" : "capacity"
			type_error(checker, argument, "expected the %s (an integer) or an allocator, not %s", what, phrase(checker, have))
		}
	}
	return type
}

// a short name for an expression, for messages
callee_name :: proc(tree: ^Tree, expression: Node_Id) -> string {
	node := tree.nodes[expression]
	#partial switch node.kind {
	case .Identifier, .StringLiteral, .IntegerLiteral, .FloatLiteral: return atom_text(tree, node.atom)
	case .Selector:                                                   return selector_name(tree, expression)
	case .FunctionCall, .Index, .Dereference:                         return callee_name(tree, Node_Id(node.slots[0]))
	}
	return "this"
}

selector_name :: proc(tree: ^Tree, selector: Node_Id) -> string {
	node := tree.nodes[selector]
	// it ends up in a diagnostic, which lives in the tree
	return strings.concatenate({callee_name(tree, Node_Id(node.slots[0])), ".", atom_text(tree, node.atom)}, tree_allocator(tree))
}

// `a, b := f() or_return`: when the last result of `f()` is false (or nil, or zero), the procedure returns that
// last result with the others zeroed, and otherwise the expression is what came before it. The procedure
// must end in the same type
check_or_return :: proc(checker: ^Checker, expression: Node_Id) -> Type {
	tree := checker.tree
	operand := Node_Id(tree.nodes[expression].slots[0])
	if checker.or_return_allowed != expression {
		type_error(checker, expression, "`or_return` goes on the whole right side of a statement, like `x := f() or_return`")
	}
	have := check_expression(checker, operand)
	if have == TYPE_INVALID do return TYPE_INVALID
	parts := type_kind(tree, have) == .Tuple ? procedure_parameters(tree, have) : []Type{have}
	last := parts[len(parts) - 1]
	#partial switch underlying_kind(tree, last) {
	case .Bool, .Enum, .Pointer:
	case:
		type_error(checker, operand, "`or_return` needs a last result that is a bool, an enum or a pointer, not %s", phrase(checker, last))
		return TYPE_INVALID
	}
	switch {
	case checker.result == TYPE_NONE:
		type_error(checker, expression, "`or_return` returns from `%s`, which has no result to return", atom_text(tree, tree.nodes[checker.procedure].atom))
	case checker.result != TYPE_INVALID:
		ends := type_kind(tree, checker.result) == .Tuple ? procedure_parameters(tree, checker.result) : []Type{checker.result}
		if ends[len(ends) - 1] != last {
			type_error(checker, expression, "`or_return` hands back %s, and `%s` ends in %s", phrase(checker, last), atom_text(tree, tree.nodes[checker.procedure].atom), phrase(checker, ends[len(ends) - 1]))
		}
	}
	rest := parts[:len(parts) - 1]
	switch len(rest) {
	case 0: return TYPE_NONE
	case 1: return rest[0]
	}
	return tuple_type(tree, rest)
}

// `proc(a: int) -> int { ... }` as a value. It is a procedure like any other, so it sees the file's names and
// its own parameters, not the variables around it: C has no closures, and Odin has none either
check_procedure_literal :: proc(checker: ^Checker, literal: Node_Id) -> Type {
	tree := checker.tree
	node := tree.nodes[literal]
	parameters := list_items(tree, node.slots[0])
	types := make([]Type, len(parameters), checker.temporary)
	for parameter, index in parameters {
		types[index] = resolve_type(checker, Node_Id(tree.nodes[parameter].slots[0]))
		tree.types[parameter] = types[index]
	}
	result := node.slots[2] != 0 ? resolve_type(checker, Node_Id(node.slots[2])) : TYPE_NONE

	outer_hidden_start, outer_hidden_end := checker.hidden_start, checker.hidden_end
	outer_procedure, outer_result, outer_loops, outer_breakables := checker.procedure, checker.result, checker.loops, checker.breakables
	outer_allowed := checker.or_return_allowed
	// it sees only the file's own names, not the locals of the procedure it is written in
	scope_start := len(checker.symbols)
	checker.hidden_start, checker.hidden_end = min(checker.file_symbols, scope_start), scope_start
	checker.procedure, checker.result = literal, result
	checker.loops, checker.breakables = 0, 0
	for parameter, index in parameters {
		declare(checker, scope_start, tree.nodes[parameter].atom, .Variable, parameter, types[index])
	}
	body := Node_Id(node.slots[1])
	check_block(checker, body)
	if result != TYPE_NONE && result != TYPE_INVALID && !block_returns(tree, body) {
		type_error(checker, Node_Id(node.slots[2]), "this procedure must return %s on every path", phrase(checker, result))
	}
	pop_scope(checker, scope_start)
	checker.hidden_start, checker.hidden_end = outer_hidden_start, outer_hidden_end
	checker.procedure, checker.result, checker.loops, checker.breakables = outer_procedure, outer_result, outer_loops, outer_breakables
	checker.or_return_allowed = outer_allowed
	return procedure_type(tree, types, result)
}

// what a conversion may turn one type into: numbers into numbers, enums and integers, and pointers and `rawptr`
conversion_allowed :: proc(tree: ^Tree, have, target: Type) -> bool {
	from, to := underlying_kind(tree, have), underlying_kind(tree, target)
	if bytes_and_text(tree, have, target) do return true
	return have == target || underlying(tree, have) == underlying(tree, target) ||
		(is_numeric(from) && is_numeric(to)) || (from == .Enum && is_integer(to)) || (is_integer(from) && to == .Enum) ||
		(from == .RawPtr && to == .Pointer) || (from == .Pointer && to == .RawPtr) || (from == .Pointer && to == .Pointer) || have == TYPE_INVALID || target == TYPE_INVALID
}

// the same bytes read another way: `string(bytes)`, `[]u8(text)`, `string(c_text)`, `cstring(pointer)`, `^u8(c_text)`
bytes_and_text :: proc(tree: ^Tree, have, target: Type) -> bool {
	from, to := underlying_kind(tree, have), underlying_kind(tree, target)
	is_bytes :: proc(tree: ^Tree, type: Type) -> bool {
		return underlying_kind(tree, type) == .Slice && underlying_kind(tree, type_element(tree, underlying(tree, type))) == .U8
	}
	is_byte_pointer :: proc(tree: ^Tree, type: Type) -> bool {
		return underlying_kind(tree, type) == .Pointer && underlying_kind(tree, type_element(tree, underlying(tree, type))) == .U8
	}
	return (to == .String && (is_bytes(tree, have) || from == .CString)) ||
		(from == .String && is_bytes(tree, target)) ||
		(to == .CString && is_byte_pointer(tree, have)) || (from == .CString && is_byte_pointer(tree, target))
}

// what a map can be keyed by: things that are equal bit for bit, or strings
hashable :: proc(kind: Type_Kind) -> bool {
	return is_integer(kind) || kind == .Bool || kind == .Enum || kind == .String
}

// the number a character literal stands for: `a` is 97, `\n` is 10, `é` is 233
char_value :: proc(text: string) -> (value: i32, ok: bool) {
	if len(text) == 0 do return 0, false
	if text[0] != '\\' {
		character, size := utf8.decode_rune_in_string(text)
		return i32(character), size == len(text) && character != utf8.RUNE_ERROR
	}
	if len(text) < 2 do return 0, false
	switch text[1] {
	case 'x', 'u', 'U':
	number, parsed := strconv.parse_i64_of_base(text[2:], 16)
	return i32(number), parsed && len(text) > 2
	case '\\', '\'', '"':
	return i32(text[1]), len(text) == 2
	}
	// a backslash and a letter that names a control character
	if at := strings.index_byte(ESCAPE_LETTERS, text[1]); at >= 0 do return ESCAPE_VALUES[at], len(text) == 2
	return 0, false
	}

	ESCAPE_LETTERS :: "nrtabfve0"
	ESCAPE_VALUES  := [len(ESCAPE_LETTERS)]i32{10, 13, 9, 7, 8, 12, 11, 27, 0}
