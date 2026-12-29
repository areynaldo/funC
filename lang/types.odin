// Types. Every type is one entry in the tree's type table, so two types are the same type
// exactly when their ids are equal. The primitive types come first and their ids are their kinds.
package lang

import "core:fmt"
import "core:strings"

Type :: distinct u32

Type_Kind :: enum u8 {
	Invalid, // unknown or wrong: errors about it were reported already, so it's accepted everywhere
	None, // what a call to a procedure without a result gives
	Nil, // the type of `nil`, which fits pointers, procedures and unions
	Bool,
	I8, // the integers have the width their name says. There is no `int`: a syntax may spell i32 that way (`type.i32 = int`)
	I16,
	I32,
	I64, // C89 has no 64-bit integer: the backend spells it with the compiler's extension
	U8,
	U16,
	U32,
	U64,
	F32,
	F64,
	String,
	CString, // C's `const char *`: what foreign procedures take. A string literal is one where one is asked for
	RawPtr, // C's `void *`: any pointer fits it, and `nil` does. A conversion takes it back to a typed pointer
	Allocator, // where memory comes from: the heap, or an arena
	Context, // what every procedure can see (`context`): the allocator `new`, `make` and `append` use when they aren't given one
	// from here on a type is made of other types or has a declaration
	Array,
	Soa_Array, // a struct's fields each in an array of their own
	Slice,
	Dynamic_Array, // a slice that grows: data, length, capacity and the allocator it grows with
	Map, // keys and values in arrays of their own, found by hashing: `element` is the value type, `count` the key type
	Pointer,
	Procedure,
	Tuple, // what a procedure with several results gives back: the types are kept like a procedure's parameters
	Struct,
	Union,
	Enum,
	Bit_Set,
	Distinct,
}

TYPE_INVALID :: Type(Type_Kind.Invalid)
TYPE_NONE :: Type(Type_Kind.None)
TYPE_NIL :: Type(Type_Kind.Nil)
TYPE_BOOL :: Type(Type_Kind.Bool)
TYPE_I32 :: Type(Type_Kind.I32) // what an integer literal is with nothing to say otherwise, and what `len` is
TYPE_F64 :: Type(Type_Kind.F64)
TYPE_STRING :: Type(Type_Kind.String)
TYPE_CSTRING :: Type(Type_Kind.CString)
TYPE_ALLOCATOR :: Type(Type_Kind.Allocator)
TYPE_CONTEXT :: Type(Type_Kind.Context)

// the names of the primitive types in source
PRIMITIVE_NAMES := #partial [Type_Kind]string {
	.Bool = "bool", .I8 = "i8", .I16 = "i16", .I32 = "i32", .I64 = "i64",
	.U8 = "u8", .U16 = "u16", .U32 = "u32", .U64 = "u64", .F32 = "f32", .F64 = "f64", .String = "string", .CString = "cstring", .RawPtr = "rawptr", .Allocator = "Allocator", .Context = "Context",
}

Type_Entry :: struct {
	kind:        Type_Kind,
	element:     Type, // what an Array, Soa_Array, Slice, Dynamic_Array, Pointer or Distinct holds; a Procedure's result; a Bit_Set's enum
	count:       u32, // an Array's length; where a Procedure's parameters start in Tree.type_lists
	declaration: Node_Id, // what names a Struct, Union, Enum, Bit_Set or Distinct
}

// An instantiated generic procedure, struct or union: a copy of the declaration with its parameters bound. The
// template (`generic`) is the instance's parent, as in Odin's `polymorphic_parent`: two instances are the same
// type exactly when they have the same parent and the same bindings, which is how `Pair(i32, f32)` written twice
// is one type, and how a procedure taking `Pair($A, $B)` recognises what it was given
Instance :: struct {
	declaration: Node_Id,
	generic:     Node_Id,
	bindings:    [MAX_TYPE_PARAMETERS]Type, // each parameter that is a type
	constants:   [MAX_TYPE_PARAMETERS]i64, // ... or a constant (`$N: int`), where `is_constant` has its bit
	is_constant: bit_set[0 ..< MAX_TYPE_PARAMETERS;u8],
}

MAX_TYPE_PARAMETERS :: 4

// A declaration that resolve_packages brought in from a package written in funC, and the name the importing
// file calls that package: `rl` for `import rl "vendor:raylib"`. With an alias the names are reached only as
// `rl.Name` (`qualified`); without one they are in the file's scope as well, as they always were
Package_Declaration :: struct {
	declaration: Node_Id,
	name:        Atom,
	qualified:   bool,
}

Call_Kind :: enum u8 {
	Procedure, // an ordinary call
	Instance, // a call of a generic procedure: `target` is the instance
	Builtin, // len, cap, new, free, make, delete, append, pop, clear, incl, excl, and the allocators
	Conversion, // `f32(x)`
	Member, // `strings.contains` as a name or a callee: `target` is the declaration `strings_contains` of a package written in funC
}

Call_Info :: struct {
	kind:   Call_Kind,
	target: Node_Id,
}

intern_type :: proc(tree: ^Tree, kind: Type_Kind, element: Type = 0, count: u32 = 0, declaration: Node_Id = 0) -> Type {
	key := [4]u32{u32(kind), u32(element), count, u32(declaration)}
	if type, found := tree.type_lookup[key]; found do return type
	append(&tree.type_entries, Type_Entry{kind, element, count, declaration})
	type := Type(len(tree.type_entries) - 1)
	tree.type_lookup[key] = type
	return type
}

procedure_type :: proc(tree: ^Tree, parameters: []Type, result: Type) -> Type {
	for entry, index in tree.type_entries {
		if entry.kind != .Procedure || entry.element != result do continue
		existing := procedure_parameters(tree, Type(index))
		if len(existing) != len(parameters) do continue
		same := true
		for parameter, parameter_index in parameters do same &&= existing[parameter_index] == parameter
		if same do return Type(index)
	}
	start := u32(len(tree.type_lists))
	if len(parameters) == 0 do start = 0
	else {
		append(&tree.type_lists, Type(len(parameters)))
		append(&tree.type_lists, ..parameters)
	}
	append(&tree.type_entries, Type_Entry{.Procedure, result, start, 0})
	return Type(len(tree.type_entries) - 1)
}

tuple_type :: proc(tree: ^Tree, types: []Type) -> Type {
	for entry, index in tree.type_entries {
		if entry.kind != .Tuple do continue
		existing := procedure_parameters(tree, Type(index))
		if len(existing) != len(types) do continue
		same := true
		for member, member_index in types do same &&= existing[member_index] == member
		if same do return Type(index)
	}
	start := u32(len(tree.type_lists))
	append(&tree.type_lists, Type(len(types)))
	append(&tree.type_lists, ..types)
	append(&tree.type_entries, Type_Entry{.Tuple, 0, start, 0})
	return Type(len(tree.type_entries) - 1)
}

// the types a tuple holds, or a procedure takes
procedure_parameters :: proc(tree: ^Tree, type: Type) -> []Type {
	start := tree.type_entries[type].count
	return tree.type_lists[start + 1:][:tree.type_lists[start]]
}

type_kind :: proc(tree: ^Tree, type: Type) -> Type_Kind {
	return tree.type_entries[type].kind
}

type_element :: proc(tree: ^Tree, type: Type) -> Type {
	return tree.type_entries[type].element
}

// a distinct type behaves like what it's made from, except that it is a type of its own
underlying :: proc(tree: ^Tree, type: Type) -> Type {
	type := type
	for tree.type_entries[type].kind == .Distinct do type = tree.type_entries[type].element
	return type
}

underlying_kind :: proc(tree: ^Tree, type: Type) -> Type_Kind {
	return tree.type_entries[underlying(tree, type)].kind
}

is_integer :: proc(kind: Type_Kind) -> bool {return kind >= .I8 && kind <= .U64}
is_float :: proc(kind: Type_Kind) -> bool {return kind == .F32 || kind == .F64}
is_numeric :: proc(kind: Type_Kind) -> bool {return is_integer(kind) || is_float(kind)}

// the declarations behind a struct, union, enum: its fields, variants or members
type_members :: proc(tree: ^Tree, type: Type) -> []Node_Id {
	return list_items(tree, tree.nodes[tree.type_entries[type].declaration].slots[0])
}

type_name :: proc(tree: ^Tree, type: Type) -> string {
	return atom_text(tree, tree.nodes[tree.type_entries[type].declaration].atom)
}

// the field of a struct, or the member of an enum, with that name
find_member :: proc(tree: ^Tree, type: Type, name: string) -> (member: Node_Id, found: bool) {
	for candidate in type_members(tree, type) do if atom_text(tree, tree.nodes[candidate].atom) == name do return candidate, true
	return 0, false
}

// which variant of a union a type is, counting from 1: 0 is nil. 0 if it's not one
variant_tag :: proc(tree: ^Tree, union_type, variant: Type) -> int {
	for member, index in type_members(tree, union_type) do if tree.types[member] == variant do return index + 1
	return 0
}

// `[5]f32`, `^Point`, `proc(int) -> bool`, as written in source
type_text :: proc(tree: ^Tree, type: Type, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(allocator)
	write_type(tree, &builder, type)
	return strings.to_string(builder)
}

write_type :: proc(tree: ^Tree, builder: ^strings.Builder, type: Type) {
	entry := tree.type_entries[type]
	switch entry.kind {
	case .Invalid:           strings.write_string(builder, "an invalid value")
	case .None:              strings.write_string(builder, "nothing")
	case .Nil:               strings.write_string(builder, "nil")
	case .Bool ..= .Context: strings.write_string(builder, PRIMITIVE_NAMES[entry.kind])
	case .Array:             fmt.sbprintf(builder, "[%d]", entry.count); write_type(tree, builder, entry.element)
	case .Soa_Array:         fmt.sbprintf(builder, "#soa[%d]", entry.count); write_type(tree, builder, entry.element)
	case .Slice:             strings.write_string(builder, "[]"); write_type(tree, builder, entry.element)
	case .Dynamic_Array:     strings.write_string(builder, "[dynamic]"); write_type(tree, builder, entry.element)
	case .Map:
		strings.write_string(builder, "map[")
		write_type(tree, builder, Type(entry.count))
		strings.write_string(builder, "]")
		write_type(tree, builder, entry.element)
	case .Pointer:           strings.write_string(builder, "^"); write_type(tree, builder, entry.element)
	case .Procedure:
		strings.write_string(builder, "proc(")
		for parameter, index in procedure_parameters(tree, type) {
			if index > 0 do strings.write_string(builder, ", ")
			write_type(tree, builder, parameter)
		}
		strings.write_string(builder, ")")
		if entry.element != TYPE_NONE {
			strings.write_string(builder, " -> ")
			write_type(tree, builder, entry.element)
		}
	case .Tuple:
		strings.write_string(builder, "(")
		for member, index in procedure_parameters(tree, type) {
			if index > 0 do strings.write_string(builder, ", ")
			write_type(tree, builder, member)
		}
		strings.write_string(builder, ")")
	case .Struct, .Union, .Enum, .Bit_Set, .Distinct:
		strings.write_string(builder, type_name(tree, type))
	}
}

// "`int`", "`[5]f32`": for messages
type_phrase :: proc(tree: ^Tree, type: Type, allocator := context.temp_allocator) -> string {
	#partial switch type_kind(tree, type) {
	case .Invalid, .None, .Nil: return type_text(tree, type, allocator)
	}
	// always in backticks, as rustc does: the printer swaps in the spelling of the syntax being shown
	return strings.concatenate({"`", type_text(tree, type, allocator), "`"}, allocator)
}

// which field of a struct an element of its literal sets: by name for `x = 1`, else by position.
// -1 when there is no such field
literal_field :: proc(tree: ^Tree, fields: []Node_Id, element: Node_Id, position: int) -> int {
	node := tree.nodes[element]
	if node.kind != .FieldInit do return position
	for field, index in fields do if tree.nodes[field].atom == node.atom do return index
	return -1
}

// the value an element of a literal stands for: itself, or what comes after `x =`
literal_element_value :: proc(tree: ^Tree, element: Node_Id) -> Node_Id {
	return tree.nodes[element].kind == .FieldInit ? Node_Id(tree.nodes[element].slots[0]) : element
}

// `Pair :: struct($A: typeid, $B: typeid) {...}`: a struct or union that has parameters, so it is a template and not a type
is_generic_record :: proc(tree: ^Tree, declaration: Node_Id) -> bool {
	node := tree.nodes[declaration]
	return (node.kind == .StructDeclaration || node.kind == .UnionDeclaration) && node.slots[1] != 0
}

// the instance a struct or union type is, if it came from a generic one
instance_of :: proc(tree: ^Tree, type: Type) -> (instance: ^Instance, ok: bool) {
	declaration := tree.type_entries[type].declaration
	if declaration == 0 do return nil, false
	for &candidate in tree.instances do if candidate.declaration == declaration do return &candidate, true
	return nil, false
}

// a generic procedure has parameter types with a `$T` in them
is_generic :: proc(tree: ^Tree, procedure: Node_Id) -> bool {
	for parameter in list_items(tree, tree.nodes[procedure].slots[0]) {
		if has_polymorphic_type(tree, Node_Id(tree.nodes[parameter].slots[0])) do return true
	}
	return false
}

has_polymorphic_type :: proc(tree: ^Tree, type_node: Node_Id) -> bool {
	node := tree.nodes[type_node]
	#partial switch node.kind {
	case .PolymorphicType:
		return true
	case .GenericType:
		for argument in list_items(tree, node.slots[0]) do if has_polymorphic_type(tree, argument) do return true
		return false
	case .ArrayType, .SoaArrayType:
		return has_polymorphic_type(tree, Node_Id(node.slots[1]))
	case .SliceType, .DynamicArrayType, .PointerType:
		return has_polymorphic_type(tree, Node_Id(node.slots[0]))
	case .ProcedureType:
		for parameter in list_items(tree, node.slots[0]) do if has_polymorphic_type(tree, parameter) do return true
		return node.slots[1] != 0 && has_polymorphic_type(tree, Node_Id(node.slots[1]))
	}
	return false
}

// A copy of a declaration's whole subtree, appended to the tree but not reachable from the file:
// the projection stays as the user wrote it, and a generic procedure's instances live next to it.
clone_subtree :: proc(tree: ^Tree, id: Node_Id) -> Node_Id {
	if id == 0 do return 0
	node := tree.nodes[id]
	cloned := node
	for field in FIELDS[node.kind] {
		switch field.kind {
		case .Atom:
		case .Child:
			cloned.slots[field.slot] = u32(clone_subtree(tree, Node_Id(node.slots[field.slot])))
		case .List:
			items := list_items(tree, node.slots[field.slot])
			items_cloned := make([]Node_Id, len(items), context.temp_allocator)
			for item, index in items do items_cloned[index] = clone_subtree(tree, item)
			cloned.slots[field.slot] = add_list(tree, items_cloned)
		}
	}
	return add_node(tree, cloned)
}
