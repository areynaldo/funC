package lang

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:unicode/utf8"

Node_Id :: distinct u32

// interned string: names and literals live once in the atom table, nodes never point into source text
Atom :: distinct u32

Atoms :: struct {
	text:   [dynamic]string,
	lookup: map[string]Atom,
}

intern :: proc(atoms: ^Atoms, text: string) -> Atom {
	if atom, ok := atoms.lookup[text]; ok do return atom
	owned := strings.clone(text, atoms.text.allocator) // atoms live as long as the table, not the caller's allocator
	atom := Atom(len(atoms.text))
	append(&atoms.text, owned)
	atoms.lookup[owned] = atom
	return atom
}

// The order matters: where several kinds could start at the same place, the parser takes the first
// that parses, so a kind comes before any kind that would also accept a prefix of it
// (`x = 1` is an assignment before it's the expression `x`)
Node_Kind :: enum u8 {
	None,
	Unparsed,
	File,
	Directive, // `#assert(x)` on its own, or `#name(args) declaration`: the one way to extend the language with annotations (directives.odin)
	Import,
	VariableDeclaration, // name := value
	TypedVariable, // name: type = value
	MultiVariable, // `a, b := f()`: after the two before it, so a single name is a VariableDeclaration
	StructDeclaration,
	UnionDeclaration,
	EnumDeclaration,
	BitSetDeclaration,
	DistinctDeclaration,
	FunctionDeclaration,
	AliasDeclaration, // `Operation :: proc(int) -> int`: another name for a type that isn't a plain name
	ConstantDeclaration,
	Parameter, // a procedure parameter or a struct field
	EnumMember,
	QualifiedType, // `rl.Color`: a type of an imported package. Before Type, whose name it starts with
	GenericType, // `Pair(i32, f32)`: a generic struct or union given its arguments. Before Type, whose name it starts with
	Type,
	PolymorphicType, // `$T`: a parameter type a generic procedure is instantiated with
	ElseIf, // the `otherwise` of an `if` that is another `if`; before Block, which could take the `if` for its first statement
	Block,
	NoBoundsCheck,
	Assignment,
	MultiAssignment, // `a, b = f()`
	AddAssignment,
	SubtractAssignment,
	MultiplyAssignment,
	DivideAssignment,
	ForRange, // `for i in 0..<n`
	ForRangeInclusive, // `for i in 0..=n`
	ForEach, // `for x in array`
	ForEachPair, // `for value, index in array` and `for key, value in map`
	If,
	While,
	TypeSwitch, // `switch shape in union_value`, before Switch: its subject would read as `shape in union_value`
	Switch,
	Case,
	Break,
	Continue,
	Defer,
	Return,
	ExpressionStatement,
	Tuple, // `x, y` after `return`: the values of a procedure with several results. Before every expression: `x` alone is a prefix of it
	ProcedureLiteral, // `proc(a: int) -> int { ... }` as a value: a procedure with no name that sees only the file's names. Before ProcedureType, which is its start
	FunctionCall,
	Selector,
	Index,
	SliceExpression,
	Dereference,
	OrReturn, // `f() or_return`: the procedure returns when the last result of `f()` is false or nil
	Or,
	And,
	Equal,
	NotEqual,
	Less,
	LessEqual,
	Greater,
	GreaterEqual,
	In, // set membership: `Flag.A in flags`
	Add,
	Subtract,
	Multiply,
	Divide,
	Remainder,
	BitOr,
	BitXor,
	BitAnd,
	ShiftLeft,
	ShiftRight,
	Negate,
	Not,
	BitNot,
	AddressOf,
	FieldInit, // `x = 1` inside a literal, before Identifier: it starts with a name too
	CompositeLiteral, // `Point{1, 2}`, before Identifier: it starts with a name too
	// the types that can stand where an expression does come after CompositeLiteral: `[2]int{1, 2}` is a
	// literal, not the type `[2]int` followed by something
	MapType, // `map[string]int`
	DynamicArrayType, // before ArrayType: `[dynamic]int` would read as an array whose length is `dynamic`
	ArrayType,
	SoaArrayType, // `#soa[N]Point`: one array per field instead of an array of structs
	SliceType,
	VariadicType, // `..int`: the last parameter's type, a slice that a call fills from its extra arguments
	PointerType,
	ProcedureType,
	TupleType, // `(int, bool)`: the results of a procedure
	CallerName, // a name from the scope of the macro's caller, written with a backtick: `game. Only a #macro may use one
	Identifier,
	StringLiteral,
	CharLiteral, // `'a'`: a rune, which is an i32
	FloatLiteral, // before IntegerLiteral: `1.5` would read as `1`
	IntegerLiteral,
}

// stored #soa, so every field is its own array: loops over `kind` and `slots` stay dense
// and never load `start`/`end`, which only diagnostics and the editor read
Node :: struct {
	kind:  Node_Kind,
	atom:  Atom,
	slots: [3]u32, // a child Node_Id, or an index into Tree.extra for a list
	start: u32, // byte range of the source the node was parsed from
	end:   u32,
	flags: bit_set[Node_Flag;u8],
	comment: u32, // an index into Tree.comments: what was written around the node in a list; 0 for nothing (comments.odin)
	spelling: Atom, // the name of the other way to write it the source used (`call.pipe`: pipe); 0 for the usual one. A mark of how
	                // its writer wanted it shown: a view with a spelling of that name prints it that way, any other ignores it
}

Node_Flag :: enum u8 {
	// a blank line separates it from the item before, in a list of one item per line.
	// Only set where a syntax's spacing wouldn't put one there anyway
	Blank_Before,
	// marked `#foreign`: the declaration lives in a C header, so there is nothing to check or write for it
	Foreign,
	// marked `#c_vararg` as well: a C function that takes any number of arguments after its own, like `printf`
	C_Vararg,
}

// Everything a tree owns lives in its own arena: nodes, lists, atoms, the diagnostics of its
// parses, and whatever a caller puts there with tree_allocator (like the source text).
// It all goes at once, with tree_reset or tree_destroy; nothing in it is freed one by one.
// The arrays point into tree.arena: don't copy a Tree after tree_init.
Tree :: struct {
	nodes: #soa[dynamic]Node,
	extra: [dynamic]u32, // lists: count followed by that many Node_Ids
	comments: [dynamic]Comment, // index 0 = no comment
	source: string, // the text of the last parse, for messages that quote it (a failed `expect`); only valid while the caller keeps it
	atoms: Atoms,
	// per node, filled by check: what each expression evaluates to, ...
	types: [dynamic]Type,
	// ... what an expression is silently converted to (a value stored in a union), 0 for nothing, ...
	targets: [dynamic]Type,
	// ... and what a call turns out to be
	calls: [dynamic]Call_Info,
	type_entries: #soa[dynamic]Type_Entry, // every type there is: a Type is an index into this
	type_lookup: map[[4]u32]Type,
	type_lists: [dynamic]Type, // procedure parameters: a count followed by that many types
	instances: [dynamic]Instance, // the generic procedures instantiated by check
	packages: [dynamic]Package_Declaration, // which package each declaration brought in by resolve_packages came from
	warnings: [dynamic]Diagnostic, // what check found that is allowed but suspicious (an unused variable): not errors, so not in the diagnostics
	tokens: [dynamic]Token, // what each piece of the parsed text is, for highlighting
	uids: [dynamic]Node_Uid, // per node, kept across parses of the same document (identity.odin)
	annotations: [dynamic]Annotation_Table, // per registered key, what its nodes carry, by uid (annotations.odin)
	no_memo: bool, // parse without remembering failures: slower on mistakes, and what the tests compare against
	stats: Parse_Stats, // what the last parse cost, to hold it to a budget (see budget_test.odin)
	next_uid: Node_Uid, // outside the arena: it survives tree_reset, so uids are never reused
	arena: virtual.Arena,
}

// Counted in rule attempts rather than time: the same on every machine, so a budget can be exact
Parse_Stats :: struct {
	rule_attempts: int, // every time a rule was tried, in both passes
	reran:         bool, // the filtered pass found a problem and the text was parsed again to report it
	rerun_attempts: int, // how many of the attempts were the second pass
}

tree_init :: proc(tree: ^Tree) {
	if err := virtual.arena_init_growing(&tree.arena); err != nil do panic("out of memory for a tree")
	tree_setup(tree)
}

tree_destroy :: proc(tree: ^Tree) {
	virtual.arena_destroy(&tree.arena)
	tree^ = {}
}

// empty the tree for the next parse of a document. The arena keeps its first block, so
// re-parsing on every keystroke reuses the same memory instead of growing
tree_reset :: proc(tree: ^Tree) {
	virtual.arena_free_all(&tree.arena)
	tree_setup(tree)
}

tree_allocator :: proc(tree: ^Tree) -> runtime.Allocator {
	return virtual.arena_allocator(&tree.arena)
}

@(private)
tree_setup :: proc(tree: ^Tree) {
	allocator := tree_allocator(tree)
	tree.nodes = make_soa(#soa[dynamic]Node, allocator)
	tree.extra = make([dynamic]u32, allocator)
	tree.comments = make([dynamic]Comment, allocator)
	tree.atoms.text = make([dynamic]string, allocator)
	tree.atoms.lookup = make(map[string]Atom, allocator)
	tree.types = make([dynamic]Type, allocator)
	tree.targets = make([dynamic]Type, allocator)
	tree.calls = make([dynamic]Call_Info, allocator)
	tree.type_entries = make_soa(#soa[dynamic]Type_Entry, allocator)
	tree.type_lookup = make(map[[4]u32]Type, allocator)
	tree.type_lists = make([dynamic]Type, allocator)
	append(&tree.type_lists, 0) // index 0 = no parameters
	tree.instances = make([dynamic]Instance, allocator)
	tree.packages = make([dynamic]Package_Declaration, allocator)
	tree.warnings = make([dynamic]Diagnostic, allocator)
	for kind in Type_Kind.Invalid ..= Type_Kind.Context do intern_type(tree, kind) // their ids are their kinds
	tree.tokens = make([dynamic]Token, allocator)
	tree.uids = make([dynamic]Node_Uid, allocator)
	tree.annotations = make([dynamic]Annotation_Table, allocator)
	append(&tree.nodes, Node{}) // index 0 = none
	append(&tree.extra, 0) // index 0 = empty list
	append(&tree.comments, Comment{}) // index 0 = none
	intern(&tree.atoms, "") // atom 0 = empty
}

// ---- scratch ----

// Temporary memory for the work inside one call: begin, allocate, end, and it's all gone.
// Savepoints nest like a stack, so a callee can take its own. The one rule: nothing
// allocated in scratch may outlive the procedure that began it (results go to the caller's allocator)
@(thread_local)
scratch_arena: virtual.Arena

Scratch :: struct {
	temp:      virtual.Arena_Temp,
	allocator: runtime.Allocator,
}

scratch_begin :: proc() -> Scratch {
	// a temp that begins before the arena has a block would never be reset
	if scratch_arena.curr_block == nil {
		if err := virtual.arena_init_growing(&scratch_arena); err != nil do panic("out of memory for scratch")
	}
	return {virtual.arena_temp_begin(&scratch_arena), virtual.arena_allocator(&scratch_arena)}
}

scratch_end :: proc(scratch: Scratch) {
	virtual.arena_temp_end(scratch.temp)
}

add_node :: proc(tree: ^Tree, node: Node) -> Node_Id {
	zone(.Add_Node)
	append(&tree.nodes, node)
	return Node_Id(len(tree.nodes) - 1)
}

add_list :: proc(tree: ^Tree, items: []Node_Id) -> u32 {
	if len(items) == 0 do return 0
	start := len(tree.extra)
	append(&tree.extra, u32(len(items)))
	for item in items do append(&tree.extra, u32(item))
	return u32(start)
}

list_items :: proc(tree: ^Tree, list: u32) -> []Node_Id {
	return transmute([]Node_Id)tree.extra[list + 1:][:tree.extra[list]]
}

atom_text :: proc(tree: ^Tree, atom: Atom) -> string {
	return tree.atoms.text[atom]
}

// ---- what each node kind holds ----

BINARY :: bit_set[Node_Kind] {
	.Or, .And, .Equal, .NotEqual, .Less, .LessEqual, .Greater, .GreaterEqual, .In,
	.Add, .Subtract, .Multiply, .Divide, .Remainder, .BitOr, .BitXor, .BitAnd, .ShiftLeft, .ShiftRight,
}
UNARY :: bit_set[Node_Kind]{.Negate, .Not, .BitNot, .AddressOf}
EXPRESSION :: BINARY + UNARY + bit_set[Node_Kind] {
	.ProcedureLiteral, .FunctionCall, .Selector, .Index, .SliceExpression, .Dereference, .OrReturn, .CompositeLiteral,
	.CallerName, .Identifier, .StringLiteral, .CharLiteral, .FloatLiteral, .IntegerLiteral,
}
TYPE :: bit_set[Node_Kind]{.QualifiedType, .GenericType, .Type, .PolymorphicType, .ArrayType, .SoaArrayType, .SliceType, .VariadicType, .DynamicArrayType, .MapType, .PointerType, .ProcedureType, .TupleType}
// what `return` takes: a value, or several
RETURN_VALUE :: EXPRESSION + bit_set[Node_Kind]{.Tuple}
// the types that start with something no expression starts with, so they can stand where an
// expression does: `make([]int, 4)`, `case []int:`. A plain `Type` is a name, which reads as an Identifier
TYPE_ARGUMENT :: bit_set[Node_Kind]{.ArrayType, .SoaArrayType, .SliceType, .DynamicArrayType, .MapType, .PointerType, .ProcedureType}
EXPRESSION_OR_TYPE :: EXPRESSION + TYPE_ARGUMENT
// what a generic type is given: types and constants, or the `$T` of a generic procedure that matches a type against `Pair($A, $B)`
GENERIC_ARGUMENT :: EXPRESSION_OR_TYPE + bit_set[Node_Kind]{.PolymorphicType}
// Unparsed is allowed where whole lines are: syntaxes with an Unparsed rule (like .func) can read it back
STATEMENT :: bit_set[Node_Kind] {
	.Unparsed, .Directive, .VariableDeclaration, .TypedVariable, .MultiVariable, .NoBoundsCheck,
	.Assignment, .MultiAssignment, .AddAssignment, .SubtractAssignment, .MultiplyAssignment, .DivideAssignment,
	.ForRange, .ForRangeInclusive, .ForEach, .ForEachPair, .If, .While, .TypeSwitch, .Switch,
	.Break, .Continue, .Defer, .Return, .ExpressionStatement,
}
DECLARATION :: bit_set[Node_Kind] {
	.Unparsed, .Directive, .Import, .VariableDeclaration, .TypedVariable, .StructDeclaration, .UnionDeclaration,
	.EnumDeclaration, .BitSetDeclaration, .DistinctDeclaration, .FunctionDeclaration, .AliasDeclaration, .ConstantDeclaration,
}
// the kinds that are one word or delimited on both sides: they never need the group around them
PRIMARY :: bit_set[Node_Kind]{.TupleType, .ProcedureLiteral, .CompositeLiteral, .CallerName, .Identifier, .StringLiteral, .CharLiteral, .FloatLiteral, .IntegerLiteral}
// kinds whose first list is never empty: `a, b = f()` has a target, or `= f()` would read as one with none
NEEDS_FIRST_ITEM :: bit_set[Node_Kind]{.MultiVariable, .MultiAssignment, .ForEachPair}
// what a literal's braces hold: values, or `name = value` for a struct
LITERAL_ELEMENT :: EXPRESSION + bit_set[Node_Kind]{.FieldInit}
// statements whose expressions are followed by a `{`: a name there is not the start of a composite literal
// (`if x == y {` would read as `y{...}`), like in Odin
CLAUSE :: bit_set[Node_Kind]{.If, .While, .ForRange, .ForRangeInclusive, .ForEach, .ForEachPair, .Switch, .TypeSwitch}

// how tightly an expression binds, the same in every syntax: `a + b * c` is `a + (b * c)`.
// Syntax files only spell operators; where a syntax needs parentheses follows from this (see compile_syntax)
PRECEDENCE := #partial [Node_Kind]u8 {
	.Or               = 1,
	.And              = 2,
	.Equal            = 3, .NotEqual = 3,
	.Less             = 4, .LessEqual = 4, .Greater = 4, .GreaterEqual = 4, .In = 4,
	.Add              = 5, .Subtract = 5, .BitOr = 5, .BitXor = 5,
	.Multiply         = 6, .Divide = 6, .Remainder = 6, .BitAnd = 6, .ShiftLeft = 6, .ShiftRight = 6,
	.Negate           = 7, .Not = 7, .BitNot = 7, .AddressOf = 7,
	.FunctionCall     = 8,
	.Selector         = 9, .Index = 9, .SliceExpression = 9, .Dereference = 9, .OrReturn = 9,
	.CompositeLiteral = 10, .ProcedureLiteral = 10, .CallerName = 10, .Identifier = 10, .StringLiteral = 10, .CharLiteral = 10, .FloatLiteral = 10, .IntegerLiteral = 10,
}

Field_Kind :: enum u8 {
	Atom, // the node's text: a name, a path, a string
	Child, // one node, in slots[slot]
	List, // a list in slots[slot]
}

Field :: struct {
	name:     string,
	kind:     Field_Kind,
	slot:     u8,
	allow:    bit_set[Node_Kind],
	optional: bool, // may be absent: a syntax writes it inside [ ]
}

// the names syntax files use for node kinds, and the fields of each.
// A syntax must use every field exactly once, so printing a tree in it and parsing that back loses nothing
KIND_NAMES := [Node_Kind]string {
	.None                = "",
	.Unparsed            = "unparsed",
	.File                = "file",
	.Directive           = "directive",
	.Import              = "import",
	.VariableDeclaration = "var",
	.TypedVariable       = "typed_var",
	.MultiVariable       = "multi_var",
	.StructDeclaration   = "struct",
	.UnionDeclaration    = "union",
	.EnumDeclaration     = "enum",
	.BitSetDeclaration   = "bit_set",
	.DistinctDeclaration = "distinct",
	.FunctionDeclaration = "proc",
	.AliasDeclaration    = "alias",
	.ConstantDeclaration = "const",
	.Parameter           = "param",
	.EnumMember          = "member",
	.QualifiedType       = "qualified_type",
	.GenericType         = "generic_type",
	.Type                = "type",
	.PolymorphicType     = "poly",
	.ArrayType           = "array",
	.SoaArrayType        = "soa_array",
	.SliceType           = "slice",
	.VariadicType        = "variadic",
	.DynamicArrayType    = "dynamic_array",
	.PointerType         = "pointer",
	.ProcedureType       = "proc_type",
	.TupleType           = "tuple_type",
	.Tuple               = "tuple",
	.Block               = "block",
	.NoBoundsCheck       = "no_bounds_check",
	.Assignment          = "assign",
	.MultiAssignment     = "multi_assign",
	.AddAssignment       = "add_assign",
	.SubtractAssignment  = "sub_assign",
	.MultiplyAssignment  = "mul_assign",
	.DivideAssignment    = "div_assign",
	.ForRange            = "for_range",
	.ForRangeInclusive   = "for_through",
	.ForEach             = "for_each",
	.If                  = "if",
	.ElseIf              = "else_if",
	.While               = "while",
	.TypeSwitch          = "type_switch",
	.Switch              = "switch",
	.Case                = "case",
	.Break               = "break",
	.Continue            = "continue",
	.Defer               = "defer",
	.Return              = "return",
	.ExpressionStatement = "expr",
	.FunctionCall        = "call",
	.Selector            = "select",
	.Index               = "index",
	.SliceExpression     = "slice_of",
	.Dereference         = "deref",
	.OrReturn            = "or_return",
	.MapType             = "map_type",
	.ForEachPair         = "for_pair",
	.ProcedureLiteral    = "proc_literal",
	.Or                  = "or",
	.And                 = "and",
	.Equal               = "eq",
	.NotEqual            = "ne",
	.Less                = "lt",
	.LessEqual           = "le",
	.Greater             = "gt",
	.GreaterEqual        = "ge",
	.In                  = "in",
	.Add                 = "add",
	.Subtract            = "sub",
	.Multiply            = "mul",
	.Divide              = "div",
	.Remainder           = "mod",
	.BitOr               = "bit_or",
	.BitXor              = "bit_xor",
	.BitAnd              = "bit_and",
	.ShiftLeft           = "shl",
	.ShiftRight          = "shr",
	.Negate              = "neg",
	.Not                 = "not",
	.BitNot              = "bit_not",
	.AddressOf           = "address",
	.FieldInit           = "field",
	.CompositeLiteral    = "literal",
	.CallerName          = "caller",
	.Identifier          = "id",
	.StringLiteral       = "str",
	.CharLiteral         = "char",
	.FloatLiteral        = "float",
	.IntegerLiteral      = "int",
}

LEFT_RIGHT :: []Field{{"left", .Child, 0, EXPRESSION, false}, {"right", .Child, 1, EXPRESSION, false}}
TARGET_VALUE :: []Field{{"target", .Child, 0, EXPRESSION, false}, {"value", .Child, 1, EXPRESSION, false}}
OPERAND :: []Field{{"operand", .Child, 0, EXPRESSION, false}}
RANGE_LOOP :: []Field {
	{"variable", .Atom, 0, {}, false},
	{"from", .Child, 0, EXPRESSION, false},
	{"to", .Child, 1, EXPRESSION, false},
	{"body", .Child, 2, {.Block}, false},
}
IF_CLAUSE :: []Field {
	{"condition", .Child, 0, EXPRESSION, false},
	{"then", .Child, 1, {.Block}, false},
	{"otherwise", .Child, 2, {.Block, .ElseIf}, true},
}
NAME_ONLY :: []Field{{"name", .Atom, 0, {}, false}}
VALUE_ONLY :: []Field{{"value", .Atom, 0, {}, false}}

FIELDS := #partial [Node_Kind][]Field {
	.Unparsed            = {{"text", .Atom, 0, {}, false}},
	.File                = {{"package", .Atom, 0, {}, false}, {"declarations", .List, 0, DECLARATION, false}},
	.Directive           = {{"name", .Atom, 0, {}, false}, {"arguments", .List, 0, EXPRESSION_OR_TYPE, false}, {"target", .Child, 1, DECLARATION + STATEMENT, true}},
	.Import              = {{"alias", .Child, 0, {.Identifier}, true}, {"path", .Atom, 0, {}, false}},
	.VariableDeclaration = {{"name", .Atom, 0, {}, false}, {"value", .Child, 0, EXPRESSION, false}},
	.TypedVariable       = {{"name", .Atom, 0, {}, false}, {"type", .Child, 0, TYPE, false}, {"value", .Child, 1, EXPRESSION, true}},
	.MultiVariable       = {{"names", .List, 0, {.Identifier}, false}, {"value", .Child, 1, EXPRESSION, false}},
	.StructDeclaration   = {{"name", .Atom, 0, {}, false}, {"parameters", .List, 1, {.Parameter}, true}, {"fields", .List, 0, {.Parameter}, false}},
	.UnionDeclaration    = {{"name", .Atom, 0, {}, false}, {"parameters", .List, 1, {.Parameter}, true}, {"variants", .List, 0, TYPE, false}},
	.EnumDeclaration     = {{"name", .Atom, 0, {}, false}, {"members", .List, 0, {.EnumMember}, false}},
	.BitSetDeclaration   = {{"name", .Atom, 0, {}, false}, {"element", .Child, 0, TYPE, false}},
	.DistinctDeclaration = {{"name", .Atom, 0, {}, false}, {"base", .Child, 0, TYPE, false}},
	.FunctionDeclaration = {
		{"name", .Atom, 0, {}, false},
		{"parameters", .List, 0, {.Parameter}, false},
		{"result", .Child, 2, TYPE, true},
		{"body", .Child, 1, {.Block}, false},
	},
	.AliasDeclaration    = {{"name", .Atom, 0, {}, false}, {"type", .Child, 0, TYPE_ARGUMENT, false}},
	.ConstantDeclaration = {{"name", .Atom, 0, {}, false}, {"value", .Child, 0, EXPRESSION, false}},
	.Parameter           = {{"name", .Atom, 0, {}, false}, {"type", .Child, 0, TYPE, false}},
	.EnumMember          = {{"name", .Atom, 0, {}, false}, {"value", .Child, 0, EXPRESSION, true}},
	.QualifiedType       = {{"package", .Child, 0, {.Identifier}, false}, {"name", .Atom, 0, {}, false}},
	.GenericType         = {{"name", .Atom, 0, {}, false}, {"arguments", .List, 0, GENERIC_ARGUMENT, false}},
	.Type                = NAME_ONLY,
	.PolymorphicType     = NAME_ONLY,
	.ArrayType           = {{"length", .Child, 0, EXPRESSION, false}, {"element", .Child, 1, TYPE, false}},
	.SoaArrayType        = {{"length", .Child, 0, EXPRESSION, false}, {"element", .Child, 1, TYPE, false}},
	.SliceType           = {{"element", .Child, 0, TYPE, false}},
	.VariadicType        = {{"element", .Child, 0, TYPE - {.VariadicType, .TupleType}, false}},
	.DynamicArrayType    = {{"element", .Child, 0, TYPE, false}},
	.PointerType         = {{"element", .Child, 0, TYPE, false}},
	.ProcedureType       = {{"parameters", .List, 0, TYPE, false}, {"result", .Child, 1, TYPE, true}},
	.TupleType           = {{"types", .List, 0, TYPE - {.TupleType}, false}},
	.Tuple               = {{"first", .Child, 0, EXPRESSION, false}, {"second", .Child, 1, EXPRESSION, false}, {"rest", .List, 2, EXPRESSION, false}},
	.Block               = {{"statements", .List, 0, STATEMENT, false}},
	.NoBoundsCheck       = {{"body", .Child, 0, {.Block}, false}},
	.Assignment          = TARGET_VALUE,
	.MultiAssignment     = {{"targets", .List, 0, EXPRESSION, false}, {"value", .Child, 1, EXPRESSION, false}},
	.AddAssignment       = TARGET_VALUE,
	.SubtractAssignment  = TARGET_VALUE,
	.MultiplyAssignment  = TARGET_VALUE,
	.DivideAssignment    = TARGET_VALUE,
	.ForRange            = RANGE_LOOP,
	.ForRangeInclusive   = RANGE_LOOP,
	.ForEach             = {{"variable", .Atom, 0, {}, false}, {"collection", .Child, 0, EXPRESSION, false}, {"body", .Child, 1, {.Block}, false}},
	.If                  = IF_CLAUSE,
	.ElseIf              = IF_CLAUSE,
	.While               = {{"condition", .Child, 0, EXPRESSION, false}, {"body", .Child, 1, {.Block}, false}},
	.TypeSwitch          = {{"binding", .Atom, 0, {}, false}, {"subject", .Child, 0, EXPRESSION, false}, {"cases", .List, 1, {.Case}, false}},
	.Switch              = {{"subject", .Child, 0, EXPRESSION, false}, {"cases", .List, 1, {.Case}, false}},
	.Case                = {{"values", .List, 0, EXPRESSION_OR_TYPE, false}, {"body", .List, 1, STATEMENT, false}},
	.Break               = {},
	.Continue            = {},
	.Defer               = {{"statement", .Child, 0, STATEMENT, false}},
	.Return              = {{"value", .Child, 0, RETURN_VALUE, true}},
	.ExpressionStatement = {{"expression", .Child, 0, EXPRESSION, false}},
	.FunctionCall        = {{"function", .Child, 0, EXPRESSION, false}, {"arguments", .List, 1, EXPRESSION_OR_TYPE, false}},
	.Selector            = {{"base", .Child, 0, EXPRESSION, false}, {"name", .Atom, 0, {}, false}},
	.Index               = {{"base", .Child, 0, EXPRESSION, false}, {"index", .Child, 1, EXPRESSION, false}},
	.SliceExpression     = {{"base", .Child, 0, EXPRESSION, false}, {"low", .Child, 1, EXPRESSION, true}, {"high", .Child, 2, EXPRESSION, true}},
	.Dereference         = {{"operand", .Child, 0, EXPRESSION, false}},
	.OrReturn            = {{"operand", .Child, 0, EXPRESSION, false}},
	.MapType             = {{"key", .Child, 0, TYPE, false}, {"value", .Child, 1, TYPE, false}},
	.ForEachPair         = {{"variables", .List, 0, {.Identifier}, false}, {"collection", .Child, 1, EXPRESSION, false}, {"body", .Child, 2, {.Block}, false}},
	.ProcedureLiteral    = {
		{"parameters", .List, 0, {.Parameter}, false},
		{"result", .Child, 2, TYPE, true},
		{"body", .Child, 1, {.Block}, false},
	},
	.Or                  = LEFT_RIGHT,
	.And                 = LEFT_RIGHT,
	.Equal               = LEFT_RIGHT,
	.NotEqual            = LEFT_RIGHT,
	.Less                = LEFT_RIGHT,
	.LessEqual           = LEFT_RIGHT,
	.Greater             = LEFT_RIGHT,
	.GreaterEqual        = LEFT_RIGHT,
	.In                  = LEFT_RIGHT,
	.Add                 = LEFT_RIGHT,
	.Subtract            = LEFT_RIGHT,
	.Multiply            = LEFT_RIGHT,
	.Divide              = LEFT_RIGHT,
	.Remainder           = LEFT_RIGHT,
	.BitOr               = LEFT_RIGHT,
	.BitXor              = LEFT_RIGHT,
	.BitAnd              = LEFT_RIGHT,
	.ShiftLeft           = LEFT_RIGHT,
	.ShiftRight          = LEFT_RIGHT,
	.Negate              = OPERAND,
	.Not                 = OPERAND,
	.BitNot              = OPERAND,
	.AddressOf           = OPERAND,
	.CompositeLiteral    = {{"type", .Child, 0, TYPE, false}, {"elements", .List, 1, LITERAL_ELEMENT, false}},
	.FieldInit           = {{"name", .Atom, 0, {}, false}, {"value", .Child, 0, EXPRESSION, false}},
	.CallerName          = NAME_ONLY,
	.Identifier          = NAME_ONLY,
	.StringLiteral       = VALUE_ONLY,
	.CharLiteral         = VALUE_ONLY,
	.FloatLiteral        = VALUE_ONLY,
	.IntegerLiteral      = VALUE_ONLY,
}

kind_by_name :: proc(name: string) -> (Node_Kind, bool) {
	for kind_name, kind in KIND_NAMES do if kind != .None && kind_name == name do return kind, true
	return .None, false
}

// ---- syntaxes ----

Syntax_Part_Kind :: enum u8 {
	Literal,
	Name,
	Quoted,
	Char, // like Quoted, between single quotes: one character, `'a'`
	Escaped, // like Quoted, but `"` and `\` inside the text are escaped: for raw text such as Unparsed lines
	Number, // digits
	Float, // digits, a dot and more digits
	Slot,
	SlotList,
	Newline,
	Indent,
	Dedent,
	Optional, // the next `length` parts are there when any of the fields in `present` is set
	Head, // an alternate rule: the first item of the list in `slot`, written apart from the rest (`a |> f(b)`: a is the first argument of f)
	Tail, // ...and the items after it
}

Syntax_Part :: struct {
	kind:    Syntax_Part_Kind,
	slot:    u8,
	length:  u8, // Optional: how many of the parts after it belong to it
	present: u8, // Optional: the fields inside it, bit n for slots[n] and bit 3 for the atom
	before:  bool, // SlotList: the separator goes before every item, not between them
	joined:  bool, // Literal, written `'else'~`: a word that the next part may continue (`else` + `if` is `elseif`)
	soft:    bool, // Newline: written as a line break, but read whether it's there or not (`{ a: int }` and the same over several lines)
	wrap:    bool, // SlotList: a line break after every separator, and the separator after the last item too (`a,\n b,\n`)
	text:    string, // Literal: the text. SlotList: the separator, "\n" for one item per line. Optional: written when absent
	empty:   string, // SlotList: the text that stands for an empty list, if an empty list would be ambiguous
	allow:   bit_set[Node_Kind], // Slot, SlotList: the kinds the field can hold
	bare:    bit_set[Node_Kind], // the subset that can appear without the syntax's group around it
}

PRESENT_ATOM :: 1 << 3

Layout :: enum u8 {
	Lines, // one statement per line, blocks delimited by the rules
	Indent, // like Lines, and a block ends where the indentation does
	Free, // newlines are plain whitespace; Newline parts are optional when parsing
}

Byte_Set :: [256]bool

// How a syntax spells one directive: `directive.macro = '@macro' [newline target]`. The name is part of the
// rule, so a directive can be a keyword or a decorator of its own. Directives without a rule use `directive`
Directive_Rule :: struct {
	name:  string,
	parts: []Syntax_Part,
}

// Another way to write one kind, for syntaxes that want one: `call.pipe = first ' |> ' function '(' rest*', ' ')'`
// reads `a |> f(b)` as the call `f(a, b)`, and `call.method = first ':' function '(' rest*', ' ')'` reads `a:f(b)`.
// The tree has no pipes and no methods: only the syntax does. It starts with `first`, the first item of the
// kind's list, so it continues an expression the way a call does. It is written in place of the usual rule
// when the `when` clause holds (`when first call`: the first item is a call; no clause: it is only ever read)
Guard :: struct {
	field: i8, // -1: the first item of the list, otherwise the slot of a child
	kinds: bit_set[Node_Kind],
}

Alternate :: struct {
	kind:        Node_Kind,
	name:        string,
	parts:       []Syntax_Part,
	prints:      bool,
	guards:      [dynamic]Guard, // all of them hold when the rule is written
	not_imported: bool, // `unless imported`: not when the first item is the name of an imported package (`fmt.println(x)` is a call of println)
}

// is `node` a plain name that an import in the tree gives: `fmt` for `import "core:fmt"`, `rl` for `import rl "vendor:raylib"`
names_import :: proc(tree: ^Tree, node: Node_Id) -> bool {
	if tree.nodes[node].kind != .Identifier do return false
	name := atom_text(tree, tree.nodes[node].atom)
	for index in 0 ..< len(tree.nodes) do if tree.nodes[index].kind == .Import {
		if import_name(tree, Node_Id(index)) == name do return true
	}
	return false
}

// the name an import gives its package in this file: the alias if there is one, else the last part of the path
import_name :: proc(tree: ^Tree, import_node: Node_Id) -> string {
	if alias := Node_Id(tree.nodes[import_node].slots[0]); alias != 0 do return atom_text(tree, tree.nodes[alias].atom)
	return package_alias(atom_text(tree, tree.nodes[import_node].atom))
}

Syntax :: struct {
	name:        string,
	title:       string,
	extension:   string,
	comment:     string,
	mark:        string, // `spelling_mark = ~`: written after a node that has a spelling of its own, `(call ...)~pipe`, and read back
	group_open:  string,
	group_close: string,
	layout:      Layout,
	spacing:     int, // blank lines around each procedure at file level
	rules:       [Node_Kind][]Syntax_Part,
	directives:  [dynamic]Directive_Rule,
	alternates:  [dynamic]Alternate,
	has_alternate: bit_set[Node_Kind],
	composite_clashes: bool, // a literal `Point{...}` opens with what a block does (`{`), so an `if x {` header can't hold one unparenthesized
	skin_names:  map[string]string, // the spelling this syntax gives a primitive type (`double`) -> the type's own name (`f64`)
	skins:       map[string]string, // and back
	first:       [Node_Kind]Byte_Set, // the bytes a kind's rule can start with (compute_first_bytes)
	follow:      [Node_Kind]Byte_Set, // for a postfix kind: what can come after its first slot (`+` for Add)
	// the same, turned around for the parser: per next byte, the kinds worth trying. `starts` holds
	// the kinds that begin with a node of their own, `continues` the postfix ones (see is_postfix);
	// `plain` and `postfix` are all of each, for when there is no byte to go by
	starts:      [256]bit_set[Node_Kind],
	lead_after_name: [Node_Kind]string, // a rule that opens with a name and then text (`name := value`): the text, which tells it from the others that open with a name
	lead_in_line: [Node_Kind]string, // a rule that opens with an expression and then text (`target = value`): the text, which has to be on the same line
	lead_type_then: [Node_Kind]string, // a rule that opens with a type and then text (`Point{...}`)
	lead:        [Node_Kind]string, // the text a rule opens with, when it opens with a literal: `(call ` in the tree form, where every rule starts with `(`
	continues:   [256]bit_set[Node_Kind],
	plain:       bit_set[Node_Kind],
	postfix:     bit_set[Node_Kind],
	reserved:    map[string]bool, // words used in literals ("def", "end", "local") can't be names
	symbols:     [dynamic]string, // runs of punctuation used in literals ("<-", "::"), for longest-match
	arena:       virtual.Arena, // everything above is allocated here
}

// ---- diagnostics ----

Diagnostic_Code :: enum u8 {
	Expected, // parse error: `expected` lists what would have been accepted, `name` what was there
	Trailing_Text,
	Undefined_Name,
	Duplicate_Name,
	Unknown_Package,
	Unknown_Member,
	Not_A_Package,
	Not_Callable,
	Not_A_Value,
	No_Value,
	Argument_Count,
	Unknown_Type,
	Unknown_Directive,
	Reserved_Name,
	Type_Error, // `detail` is the whole message, built by the checker in the tree arena
	Invalid_Syntax, // a syntax file is wrong: `detail` says how
	Unsupported, // a backend can't compile this yet: `detail` says what
	Too_Deep, // brackets or blocks nested past MAX_NESTING: the program is read no further
	// warnings: code that is allowed, and probably not what was meant. They come after the errors so the numbers of those stay put
	Unused_Variable,
	Unused_Import,
}

// An error stops the program from being compiled; a warning doesn't. Warnings are kept in tree.warnings, apart from the
// diagnostics that check reports, so that "no diagnostics" keeps meaning "this program is fine" for everyone who asks
Severity :: enum u8 {
	Error,
	Warning,
}

// How deep one expression or block may nest. Real programs stay under 30. It keeps a damaged or hostile input
// from using up the stack, which in a browser is small
MAX_NESTING :: 400

Expectation :: struct {
	text:         string,
	literal:      bool, // shown in backticks
	// it would only have continued an expression that was already complete, like an operator
	// after `f(x`: shown only when nothing else was expected there
	continuation: bool,
}

// structured, and only turned into text by diagnostic_message when shown.
// Strings are borrowed: from the tree's atoms, the source, or the syntax
Diagnostic :: struct {
	code:           Diagnostic_Code,
	severity:       Severity,
	start:          u32,
	end:            u32,
	name:           string,
	detail:         string,
	label:          string, // what to say under the underlined code: "expected `int`, found a string"
	help:           string, // a suggestion: "a similar name exists: `fib`"
	rule:           Node_Kind, // Expected: the innermost rule that was open where it failed ("in this call")
	related:        [2]u32, // Expected: where an opening bracket that was never closed is; both 0 for none
	numbers:        [3]i32, // Argument_Count: least, most (-1 = any), given
	expected:       [8]Expectation,
	expected_count: u8,
}

// "`,` or `)`", "an expression": what would have been right here. A long list of everything that can
// start an expression or a type is just said as that
expected_list :: proc(diagnostic: Diagnostic, allocator := context.temp_allocator) -> string {
	expected := diagnostic.expected
	// what would have finished the code is the point; what could have continued it only if there's nothing else
	shown := make([dynamic]Expectation, 0, len(expected), allocator)
	for expectation in expected[:diagnostic.expected_count] do if !expectation.continuation do append(&shown, expectation)
	if len(shown) == 0 do for expectation in expected[:diagnostic.expected_count] do append(&shown, expectation)
	has :: proc(shown: [dynamic]Expectation, text: string) -> bool {
		for expectation in shown do if expectation.text == text do return true
		return false
	}
	if has(shown, "a name") {
		if has(shown, "-") || has(shown, "!") do return "an expression"
		if has(shown, "[dynamic]") || has(shown, "^") || has(shown, "*") && len(shown) > 3 do return "a type"
	}
	builder := strings.builder_make(allocator)
	count := len(shown)
	if count == 0 do strings.write_string(&builder, "something else")
	for expectation, index in shown {
		if index > 0 do strings.write_string(&builder, index + 1 == count ? " or " : ", ")
		if expectation.literal do fmt.sbprintf(&builder, "`%s`", expectation.text)
		else do strings.write_string(&builder, expectation.text)
	}
	return strings.to_string(builder)
}

diagnostic_message :: proc(diagnostic: Diagnostic, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(allocator)
	switch diagnostic.code {
	case .Expected:
		strings.write_string(&builder, "expected ")
		strings.write_string(&builder, expected_list(diagnostic, allocator))
		if diagnostic.name != "" do fmt.sbprintf(&builder, ", found `%s`", diagnostic.name)
		else if diagnostic.detail != "" do fmt.sbprintf(&builder, ", found %s", diagnostic.detail)
	case .Too_Deep:
		fmt.sbprintf(&builder, "nested too deeply: brackets and blocks go %d levels at most", MAX_NESTING)
	case .Trailing_Text:
		fmt.sbprintf(&builder, "expected a declaration, found `%s`", diagnostic.name)
	case .Undefined_Name:
		fmt.sbprintf(&builder, "`%s` is not defined", diagnostic.name)
	case .Duplicate_Name:
		fmt.sbprintf(&builder, "`%s` is already defined here", diagnostic.name)
	case .Unknown_Package:
		fmt.sbprintf(&builder, "unknown package \"%s\"", diagnostic.name)
	case .Unknown_Member:
		fmt.sbprintf(&builder, "package `%s` has no `%s`", diagnostic.name, diagnostic.detail)
	case .Not_A_Package:
		fmt.sbprintf(&builder, "`%s` has no members: only packages, structs and enums have them", diagnostic.name)
	case .Not_Callable:
		fmt.sbprintf(&builder, "`%s` is %s, not a procedure", diagnostic.name, diagnostic.detail)
	case .Not_A_Value:
		fmt.sbprintf(&builder, "`%s` is %s, it can't be used as a value", diagnostic.name, diagnostic.detail)
	case .No_Value:
		fmt.sbprintf(&builder, "`%s` does not return a value", diagnostic.name)
	case .Argument_Count:
		least, most, given := diagnostic.numbers[0], diagnostic.numbers[1], diagnostic.numbers[2]
		fmt.sbprintf(&builder, "`%s` takes ", diagnostic.name)
		switch {
		case most == 0:     strings.write_string(&builder, "no arguments")
		case most < 0:      fmt.sbprintf(&builder, "at least %d argument%s", least, least == 1 ? "" : "s")
		case least == most: fmt.sbprintf(&builder, "%d argument%s", least, least == 1 ? "" : "s")
		case:               fmt.sbprintf(&builder, "%d to %d arguments", least, most)
		}
		fmt.sbprintf(&builder, ", got %d", given)
	case .Unknown_Directive:
		fmt.sbprintf(&builder, "unknown directive `#%s`", diagnostic.name)
	case .Unknown_Type:
		fmt.sbprintf(&builder, "unknown type `%s`", diagnostic.name)
	case .Reserved_Name:
		fmt.sbprintf(&builder, "`%s` is reserved, pick another name", diagnostic.name)
	case .Unused_Variable:
		fmt.sbprintf(&builder, "`%s` is declared but never used", diagnostic.name)
	case .Unused_Import:
		fmt.sbprintf(&builder, "`%s` is imported but never used", diagnostic.name)
	case .Type_Error, .Invalid_Syntax, .Unsupported:
		strings.write_string(&builder, diagnostic.detail)
	}
	return strings.to_string(builder)
}

// 1-based line and column of a byte offset, for printing; the LSP does its own (UTF-16) conversion
line_column :: proc(source: string, offset: u32) -> (line, column: int) {
	line, column = 1, 1
	for character in source[:min(int(offset), len(source))] {
		if character == '\n' {
			line, column = line + 1, 1
		} else {
			column += 1
		}
	}
	return
}

// ---- printing ----

Printer :: struct {
	tree:        ^Tree,
	syntax:      ^Syntax,
	output:      strings.Builder,
	indentation: int,
	runs:        ^[dynamic]Run, // when set, where every node lands in the output (see render_tree)
	parent:      u32, // the run being printed
}

print_tree :: proc(tree: ^Tree, syntax: ^Syntax, root: Node_Id, allocator := context.allocator) -> string {
	zone(.Print)
	printer := Printer {
		tree   = tree,
		syntax = syntax,
		output = strings.builder_make(allocator),
	}
	print_node(&printer, root)
	return strings.to_string(printer.output)
}

print_newline :: proc(printer: ^Printer) {
	strings.write_byte(&printer.output, '\n')
	for _ in 0 ..< printer.indentation do strings.write_string(&printer.output, "    ")
}

// a child this syntax can't write bare at this place (like a call as a Haskell argument) gets the group around it
print_child :: proc(printer: ^Printer, part: Syntax_Part, child: Node_Id, owner := Node_Kind.None) {
	kind := printer.tree.nodes[child].kind
	grouped := kind != .None && kind not_in part.bare
	// a node written in another way that starts with an expression (`a |> f()`) would take whatever
	// comes before it as its first item, when it is an operand of something
	if !grouped && PRECEDENCE[owner] > 0 && part.kind == .Slot && find_alternate(printer, printer.tree.nodes[child]) != nil do grouped = true
	// `a.b(c)` is read as a method call where a spelling like that is: another call of a selection needs the group
	// (`fmt.println(x)` doesn't, as `fmt` is a package)
	if !grouped && kind == .Selector && part.kind == .Slot && owner in printer.syntax.has_alternate {
		for alternate in printer.syntax.alternates do if alternate.kind == owner && alternate.not_imported {
			if !names_import(printer.tree, Node_Id(printer.tree.nodes[child].slots[0])) do grouped = true
			break
		}
	}
	if grouped do strings.write_string(&printer.output, printer.syntax.group_open)
	print_node(printer, child)
	if grouped do strings.write_string(&printer.output, printer.syntax.group_close)
}

// the blank lines a syntax always puts between two items of a line list: around procedures
blank_lines :: proc(syntax: ^Syntax, before, after: Node_Kind) -> int {
	return before == .FunctionDeclaration || after == .FunctionDeclaration ? syntax.spacing : 0
}

print_node :: proc(printer: ^Printer, node_id: Node_Id) {
	node := printer.tree.nodes[node_id]
	run := NO_RUN
	if printer.runs != nil && node_id != 0 {
		run = u32(len(printer.runs))
		append(printer.runs, Run{start = u32(strings.builder_len(printer.output)), node = node_id, parent = printer.parent})
		printer.parent = run
	}
	defer if run != NO_RUN {
		printer.runs[run].end = u32(strings.builder_len(printer.output))
		printer.parent = printer.runs[run].parent
	}
	if node.kind == .Unparsed && len(printer.syntax.rules[.Unparsed]) == 0 {
		strings.write_string(&printer.output, atom_text(printer.tree, node.atom)) // broken text stays as typed
		return
	}
	if node.kind == .File && node.comment != 0 {
		print_leading(printer, printer.tree.comments[node.comment], false)
		print_newline(printer)
	}
	rule := printer.syntax.rules[node.kind]
	if node.kind == .Directive do for override in printer.syntax.directives {
		if override.name == atom_text(printer.tree, node.atom) {rule = override.parts; break}
	}
	if alternate := find_alternate(printer, node); alternate != nil do rule = alternate.parts
	print_parts(printer, node, rule)
	if node.spelling != 0 && printer.syntax.mark != "" {
		strings.write_string(&printer.output, printer.syntax.mark)
		strings.write_string(&printer.output, atom_text(printer.tree, node.spelling))
	}
}

// the other way to write a node that this syntax prefers for it, if any (`a |> f(b)` for a call whose first argument is a call)
find_alternate :: proc(printer: ^Printer, node: Node) -> ^Alternate {
	if node.kind not_in printer.syntax.has_alternate do return nil
	// the way its writer spelled it, when this syntax has a spelling of that name, wherever it would not choose it
	if node.spelling != 0 {
		name := atom_text(printer.tree, node.spelling)
		for &alternate in printer.syntax.alternates {
			if alternate.kind != node.kind || alternate.name != name do continue
			items := list_items(printer.tree, node.slots[alternate.parts[0].slot])
			if len(items) == 0 || (alternate.not_imported && names_import(printer.tree, items[0])) do break
			return &alternate
		}
	}
	return default_alternate(printer.tree, printer.syntax, node)
}

// what a spelling says about its own children (`when function id`) is also what it can be read as: `a.b.c(d)` is the call
// of `c` with `a.b`, not of `b.c` with `a`
child_guards_hold :: proc(tree: ^Tree, alternate: Alternate, node: Node) -> bool {
	for guard in alternate.guards do if guard.field >= 0 {
		if tree.nodes[Node_Id(node.slots[guard.field])].kind not_in guard.kinds do return false
	}
	return true
}

// the spelling this syntax chooses for a node by itself, from what its `when` says: no mark involved
default_alternate :: proc(tree: ^Tree, syntax: ^Syntax, node: Node) -> ^Alternate {
	if node.kind not_in syntax.has_alternate do return nil
	for &alternate in syntax.alternates {
		if alternate.kind != node.kind || !alternate.prints do continue
		items := list_items(tree, node.slots[alternate.parts[0].slot])
		if len(items) == 0 do continue
		if alternate.not_imported && names_import(tree, items[0]) do continue
		held := true
		for guard in alternate.guards {
			target := guard.field < 0 ? items[0] : Node_Id(node.slots[guard.field])
			if tree.nodes[target].kind not_in guard.kinds do held = false
		}
		if held do return &alternate
	}
	return nil
}

// whether an Optional group's fields are set on this node
is_present :: proc(node: Node, group: Syntax_Part) -> bool {
	for slot in 0 ..< 3 do if group.present & (1 << uint(slot)) != 0 && node.slots[slot] != 0 do return true
	return group.present & PRESENT_ATOM != 0 && node.atom != 0
}

// the items of a SlotList, or of a Tail (all but the first): separators, line breaks and the comments around the items
print_list :: proc(printer: ^Printer, node: Node, part: Syntax_Part) {
	items := list_items(printer.tree, node.slots[part.slot])
	if part.kind == .Tail do items = items[min(1, len(items)):]
	if len(items) == 0 do strings.write_string(&printer.output, part.empty)
	for item, item_index in items {
		comment := printer.tree.comments[printer.tree.nodes[item].comment]
		if part.text == "\n" {
			if item_index > 0 {
				print_trailing(printer, printer.tree.nodes[items[item_index - 1]].comment)
				blank := blank_lines(printer.syntax, printer.tree.nodes[items[item_index - 1]].kind, printer.tree.nodes[item].kind)
				if blank == 0 && .Blank_Before in printer.tree.nodes[item].flags do blank = 1
				// bare newlines: a blank line has no indentation to trail
				for _ in 0 ..< blank do strings.write_byte(&printer.output, '\n')
			}
			print_leading(printer, comment, true)
			print_newline(printer)
		} else if part.wrap && item_index > 0 {
			strings.write_string(&printer.output, part.text)
			print_trailing(printer, printer.tree.nodes[items[item_index - 1]].comment)
			print_leading(printer, comment, true)
			print_newline(printer)
		} else if part.wrap && (comment.note != 0 || comment.doc != 0) {
			// the first item follows a newline the rule printed: its comments go where it would have
			print_leading(printer, comment, false)
			print_newline(printer)
		} else if part.before || item_index > 0 {
			strings.write_string(&printer.output, part.text)
		}
		print_child(printer, part, item, node.kind)
	}
	if part.wrap && len(items) > 0 do strings.write_string(&printer.output, part.text)
	if len(items) > 0 {
		last := printer.tree.nodes[items[len(items) - 1]].comment
		if (part.text == "\n" || part.wrap) && printer.tree.comments[last].trailing != 0 {
			print_trailing(printer, last)
			// a comment runs to the end of the line, and a free layout has its closing `)` right after the list
			if part.text == "\n" && printer.syntax.layout == .Free {
				printer.indentation -= 1
				print_newline(printer)
				printer.indentation += 1
			}
		}
	}
}

print_parts :: proc(printer: ^Printer, node: Node, parts: []Syntax_Part) {
	text := atom_text(printer.tree, node.atom)
	for index := 0; index < len(parts); index += 1 {
		part := parts[index]
		switch part.kind {
		case .Literal:
			strings.write_string(&printer.output, part.text)
		case .Name, .Number, .Float:
			spelling := text
			if part.kind == .Name && (node.kind == .Type || node.kind == .Identifier) do spelling = printer.syntax.skins[text] or_else text
			strings.write_string(&printer.output, spelling)
		case .Quoted:
			strings.write_byte(&printer.output, '"')
			strings.write_string(&printer.output, text)
			strings.write_byte(&printer.output, '"')
		case .Char:
			strings.write_byte(&printer.output, '\'')
			strings.write_string(&printer.output, text)
			strings.write_byte(&printer.output, '\'')
		case .Escaped:
			strings.write_byte(&printer.output, '"')
			for character in transmute([]u8)text {
				if character == '"' || character == '\\' do strings.write_byte(&printer.output, '\\')
				strings.write_byte(&printer.output, character)
			}
			strings.write_byte(&printer.output, '"')
		case .Slot:
			print_child(printer, part, Node_Id(node.slots[part.slot]), node.kind)
		case .Head:
			print_child(printer, part, Node_Id(list_items(printer.tree, node.slots[part.slot])[0]), node.kind)
		case .SlotList, .Tail:
			print_list(printer, node, part)
		case .Newline:
			print_newline(printer)
		case .Indent:
			printer.indentation += 1
		case .Dedent:
			printer.indentation -= 1
		case .Optional:
			group := parts[index + 1:][:part.length]
			if is_present(node, part) do print_parts(printer, node, group)
			else do strings.write_string(&printer.output, part.text)
			index += int(part.length)
		}
	}
}

// ---- parsing ----

Parser :: struct {
	tree:           ^Tree,
	syntax:         ^Syntax,
	source:         string,
	position:       int,
	bracket_depth:  int, // > 0 inside delimited lists like `(a, b)`: newlines count as spaces
	no_composite:   bool, // inside the header of an `if`, `for` or `switch`: `x {` starts the body, not a literal
	indent_column:  int, // column of the enclosing statement list
	scratch:        [dynamic]Node_Id, // list items being collected, in scratch memory
	temporary:      runtime.Allocator, // scratch, for the rest of the parse's temporaries
	// everything that would have been accepted at the furthest position any rule reached:
	// that's where the real mistake is
	fail_position:  int,
	peeked:         int, // where the last peek_byte found the next byte, past the spaces
	fail_rule:      Node_Kind, // the innermost rule open where it failed, and how deep that was
	fail_depth:     int,
	rule:           Node_Kind, // the rule being read now
	rule_depth:     int,
	expected:       [8]Expectation,
	expected_count: u8,
	continue_at:    int, // where an expression could go on with an operator, a call or a member
	// skip the kinds whose rule can't start with the next byte. It also skips what those would have
	// reported as expected, so a parse that has diagnostics is run again without it
	filter:         bool,
	attempts:       int, // rules tried, for Parse_Stats
	// Rules that failed where they started, under the same context. After a mistake deep inside
	// nested blocks every enclosing rule gives up and its parent tries another kind on the same text,
	// which fails the same way: without this the work doubles with each level of nesting. Only
	// failures are kept (a success points at nodes that `restore` may drop), and a repeated failure
	// would report what the first one did, so nothing changes in the diagnostics
	failed:         map[Memo_Key]u32, // into `failures`
	failures:       [dynamic]Failure,
	diagnostics:    [dynamic]Diagnostic,
	head:           Node_Id, // an alternate rule is being read: the first item of its list, read before the rest
	depth:          int, // how many parse_kinds are open
	too_deep:       bool, // the nesting limit was reached somewhere (kept when the parse backtracks)
	no_postfix:     bit_set[Node_Kind], // kinds the next operand doesn't continue with: `a |> f(b)` reads `f`, and the `(b)` is the pipe's
	base_grouped:   bool, // the expression a postfix rule continues was inside the syntax's group
	claim:          int, // where the last trailing comment started: a list item that ends where its last child does must not take the child's (comments.odin)
}

Parser_State :: struct {
	position, nodes, extra, scratch, diagnostics, tokens, comments, claim: int,
}

// atoms are not rolled back: interning is idempotent, a discarded name just stays in the table
save :: proc(parser: ^Parser) -> Parser_State {
	zone(.Save_Restore)
	return {
		parser.position,
		len(parser.tree.nodes),
		len(parser.tree.extra),
		len(parser.scratch),
		len(parser.diagnostics),
		len(parser.tree.tokens),
		len(parser.tree.comments),
		parser.claim,
	}
}

restore :: proc(parser: ^Parser, state: Parser_State) {
	zone(.Save_Restore)
	parser.position = state.position
	resize(&parser.tree.nodes, state.nodes)
	resize(&parser.tree.extra, state.extra)
	resize(&parser.scratch, state.scratch)
	resize(&parser.diagnostics, state.diagnostics)
	resize(&parser.tree.tokens, state.tokens)
	resize(&parser.tree.comments, state.comments)
	parser.claim = state.claim
}

fail :: proc(parser: ^Parser, what: string, literal := false) {
	// a `)` missing at the end of a line is reported there, not where the next line starts
	position := parser.position
	content_end := position
	for content_end > 0 && strings.index_byte(" \t\r\n", parser.source[content_end - 1]) >= 0 do content_end -= 1
	if strings.index_byte(parser.source[content_end:position], '\n') >= 0 do position = content_end

	text := literal ? strings.trim_space(what) : what
	expect(parser, position, {text, literal, parser.position == parser.continue_at})
}

// the furthest place a rule got, and what would have been accepted there: the reason it failed
Failure :: struct {
	position:     int,
	expected:     [8]Expectation,
	expected_count: u8,
	rule:         Node_Kind, // the innermost rule that was open at that position, to say "in this call"
	depth:        int,
}

// A failure at `position` with `rule` open `depth` levels deep. Only the furthest position is kept, and at it the
// innermost rule; false when this one is nearer than what is kept and is to be ignored
reach :: proc(parser: ^Parser, position: int, rule: Node_Kind, depth: int) -> bool {
	if position < parser.fail_position do return false
	if position > parser.fail_position {
		parser.fail_position = position
		parser.expected_count = 0
		parser.fail_rule, parser.fail_depth = rule, depth
	} else if depth > parser.fail_depth {
		parser.fail_rule, parser.fail_depth = rule, depth
	}
	return true
}

// `expectation` could have been written at `position`
expect :: proc(parser: ^Parser, position: int, expectation: Expectation) {
	if !reach(parser, position, parser.rule, parser.rule_depth) do return
	if expectation.text == "" do return
	for &known in parser.expected[:parser.expected_count] {
		if known.text == expectation.text && known.literal == expectation.literal {
			known.continuation &&= expectation.continuation
			return
		}
	}
	if int(parser.expected_count) < len(parser.expected) {
		parser.expected[parser.expected_count] = expectation
		parser.expected_count += 1
		return
	}
	// full: a real expectation pushes out one that would only have continued
	if !expectation.continuation {
		for &known in parser.expected do if known.continuation {
			known = expectation
			return
		}
	}
}

current_failure :: proc(parser: ^Parser) -> Failure {
	return {parser.fail_position, parser.expected, parser.expected_count, parser.fail_rule, parser.fail_depth}
}

set_failure :: proc(parser: ^Parser, failure: Failure) {
	parser.fail_position, parser.expected, parser.expected_count = failure.position, failure.expected, failure.expected_count
	parser.fail_rule, parser.fail_depth = failure.rule, failure.depth
}

// what a rule that was skipped, or that ran apart from the others, adds to the failure so far
merge_failure :: proc(parser: ^Parser, failure: Failure) {
	failure := failure // to slice its array
	if !reach(parser, failure.position, failure.rule, failure.depth) do return
	for expectation in failure.expected[:failure.expected_count] do expect(parser, failure.position, expectation)
}

// what the source has at `position`, for "expected X, found Y"
found_at :: proc(source: string, position: int) -> (token, description: string) {
	if position >= len(source) do return "", "the end of the file"
	if source[position] == '\n' || source[position] == '\r' do return "", "the end of the line"
	end := position
	if is_word(source[end]) {
		for end < len(source) && is_word(source[end]) do end += 1
	} else {
		_, size := utf8.decode_rune_in_string(source[position:])
		end += size
	}
	return source[position:end], ""
}

expected_diagnostic :: proc(parser: ^Parser) -> Diagnostic {
	token, description := found_at(parser.source, parser.fail_position)
	return {
		code = .Expected,
		start = u32(parser.fail_position),
		end = u32(parser.fail_position + len(token)),
		name = token,
		detail = description,
		expected = parser.expected,
		expected_count = parser.expected_count,
		rule = parser.fail_rule,
		related = unclosed_bracket(parser.source, parser.fail_position, parser.expected[:parser.expected_count]),
	}
}

// where the bracket that a missing `)`, `]` or `}` would have closed was opened: the last one before `position` that was
// never closed. Strings and the syntax's comments are skipped. {0, 0} when nothing is expected to close, or nothing is open
unclosed_bracket :: proc(source: string, position: int, expected: []Expectation) -> [2]u32 {
	wanted: u8
	for expectation in expected do if expectation.literal && len(expectation.text) == 1 && strings.index_byte(")]}", expectation.text[0]) >= 0 do wanted = expectation.text[0]
	if wanted == 0 do return {}
	opened := make([dynamic]int, 0, 16, context.temp_allocator)
	index, limit := 0, min(position, len(source))
	for index < limit {
		character := source[index]
		switch character {
		case '"', '\'':
			// a string: to its closing quote on the same line
			index += 1
			for index < limit && source[index] != character && source[index] != '\n' {
				if source[index] == '\\' do index += 1
				index += 1
			}
		case '(', '[', '{':
			append(&opened, index)
		case ')', ']', '}':
			if len(opened) > 0 do pop(&opened)
		}
		index += 1
	}
	closing := [3]u8{')', ']', '}'}
	for len(opened) > 0 {
		at := pop(&opened)
		if closing[strings.index_byte("([{", source[at])] == wanted do return {u32(at), u32(at + 1)}
	}
	return {}
}

// a rule that starts with a slot accepting its own kind (like `$function(...)`) is postfix:
// it's applied after a base expression was parsed, which avoids infinite left recursion
is_postfix :: proc(kind: Node_Kind, rule: []Syntax_Part) -> bool {
	return len(rule) > 0 && rule[0].kind == .Slot && kind in rule[0].allow
}

// A list with one item to a line (a block's statements, a file's declarations): items are collected in parser.scratch.
// `region_start` is where the comments before the first item start; after that, where the item before ended
parse_line_items :: proc(parser: ^Parser, part: ^Syntax_Part, scratch_start, region_start: int) {
	region_start, drop_first := region_start, false
	saved_bracket_depth, saved_column := parser.bracket_depth, parser.indent_column
	parser.bracket_depth = 0
	list_column := -1
	for {
		state := save(parser)
		if !match_newline(parser) do break
		if parser.syntax.layout == .Indent {
			current_column := column(parser)
			if list_column < 0 &&
			   current_column <= saved_column {restore(parser, state); break}
			if list_column >= 0 &&
			   current_column != list_column {restore(parser, state); break}
			list_column = current_column
			parser.indent_column = list_column
		}
		item_start := parser.position
		item_state := save(parser)
		parser.fail_position, parser.expected_count = item_start, 0
		item, item_ok := parse_kinds(parser, part.allow, part.bare)
		if item_ok && !at_line_end(parser) {
			fail(parser, "the end of the line")
			restore(parser, item_state)
			item_ok = false
		}
		if !item_ok {
			if parser.fail_position == item_start {restore(parser, state); break}
			item = recover_line(parser, item_start)
		}
		blank_before := attach_comments(parser, part, item, region_start, drop_first)
		// a blank line the user put there is kept, unless the syntax's spacing puts one there anyway
		if len(parser.scratch) > scratch_start {
			previous := parser.tree.nodes[parser.scratch[len(parser.scratch) - 1]]
			current := &parser.tree.nodes[item]
			if blank_lines(parser.syntax, previous.kind, current.kind) == 0 && blank_before {
				current.flags += {.Blank_Before}
			}
		}
		region_start, drop_first = int(parser.tree.nodes[item].end), true
		append(&parser.scratch, item)
	}
	parser.bracket_depth, parser.indent_column = saved_bracket_depth, saved_column
}

// A list written between brackets or after spaces: `(a, b)`, `f a b`. `(a,\n b)` can span lines; a list separated
// only by spaces ends at the line
parse_delimited_items :: proc(parser: ^Parser, part: ^Syntax_Part, scratch_start, region_start: int) {
	region_start, drop_first := region_start, false
	delimited := strings.trim_space(part.text) != ""
	saved_no_composite := parser.no_composite
	if delimited do parser.bracket_depth, parser.no_composite = parser.bracket_depth + 1, false
	for {
		state := save(parser)
		if (part.before || len(parser.scratch) > scratch_start) && !match_literal(parser, part.text) do break
		item, item_ok := parse_kinds(parser, part.allow, part.bare)
		if !item_ok {restore(parser, state); break}
		if part.wrap {
			attach_comments(parser, part, item, region_start, drop_first)
			region_start, drop_first = int(parser.tree.nodes[item].end), true
		}
		append(&parser.scratch, item)
	}
	if part.wrap && len(parser.scratch) > scratch_start do match_literal(parser, part.text) // a comma after the last one
	if delimited do parser.bracket_depth, parser.no_composite = parser.bracket_depth - 1, saved_no_composite
}

parse_list :: proc(parser: ^Parser, part: ^Syntax_Part) -> (list: u32, ok: bool) {
	zone(.Parse_List)
	scratch_start := len(parser.scratch)
	region_start := first_region_start(parser, parser.position) // where the comments before the first item start
	if part.text == "\n" do parse_line_items(parser, part, scratch_start, region_start)
	else do parse_delimited_items(parser, part, scratch_start, region_start)

	count := len(parser.scratch) - scratch_start
	list = add_list(parser.tree, parser.scratch[scratch_start:])
	resize(&parser.scratch, scratch_start)
	if count == 0 && part.empty != "" do return 0, match_literal(parser, part.empty)
	return list, true
}

recover_line :: proc(parser: ^Parser, start: int) -> Node_Id {
	append(&parser.diagnostics, expected_diagnostic(parser))
	parser.position = start
	for parser.position < len(parser.source) && parser.source[parser.position] != '\n' do parser.position += 1
	line := strings.trim_right(parser.source[start:parser.position], "\r")
	return add_node(
		parser.tree,
		Node {
			kind = .Unparsed,
			atom = intern(&parser.tree.atoms, line),
			start = u32(start),
			end = u32(start + len(line)),
		},
	)
}

// What a rule's outcome depends on besides the text from its start: its kind, and the context it's in,
// in two words so that hashing it is cheap. Limits: 4 GB of source, 255 levels of brackets
Memo_Key :: [2]u64

memo_key :: proc(parser: ^Parser, kind: Node_Kind) -> Memo_Key {
	bracket_depth := u64(min(parser.bracket_depth, 255))
	return {
		u64(parser.position) | u64(kind) << 32 | bracket_depth << 40 | u64(parser.no_composite) << 48,
		u64(parser.indent_column + 1) | u64(parser.continue_at + 1) << 32, // only changes what's reported, but that is kept too
	}
}

// A rule is run apart from what failed before it, so its own failure is known: the furthest place it
// got and what it would have accepted there. That is merged into the parser's and, when the rule
// fails after real work, kept: the same rule at the same place in the same context fails the same way.
parse_rule :: proc(parser: ^Parser, kind: Node_Kind, first_child: Node_Id) -> (Node_Id, bool) {
	// a rule that continues a left operand (`first_child`) depends on that node too: not kept
	if first_child != 0 || parser.tree.no_memo do return parse_rule_from_start(parser, kind, first_child)
	zone(.Parse_Rule)
	key := memo_key(parser, kind)
	if index, known := parser.failed[key]; known {
		merge_failure(parser, parser.failures[index])
		return 0, false
	}
	outer := current_failure(parser)
	set_failure(parser, {})
	attempts := parser.attempts
	node, ok := parse_rule_from_start(parser, kind, 0)
	own := current_failure(parser)
	// a rule that fails at once costs less to run again than to look up
	if !ok && parser.attempts - attempts > MEMO_WORTH {
		parser.failed[key] = u32(len(parser.failures))
		append(&parser.failures, own)
	}
	set_failure(parser, outer)
	merge_failure(parser, own)
	return node, ok
}

MEMO_WORTH :: 1 // attempts a failed rule must have made inside it to be worth keeping

parse_rule_from_start :: proc(parser: ^Parser, kind: Node_Kind, first_child: Node_Id) -> (Node_Id, bool) {
	zone(.Rule_Body)
	parser.attempts += 1
	saved_rule := parser.rule
	parser.rule, parser.rule_depth = kind, parser.rule_depth + 1
	defer parser.rule, parser.rule_depth = saved_rule, parser.rule_depth - 1
	skip_space(parser)
	node := Node {
		kind  = kind,
		start = u32(parser.position),
	}
	rule := parser.syntax.rules[kind]
	start_index := 0
	if first_child != 0 {
		node.slots[rule[0].slot] = u32(first_child)
		node.start = parser.tree.nodes[first_child].start
		start_index = 1
	}
	tokens_start := len(parser.tree.tokens)
	spelled := first_child != 0 && parse_alternate_spelling(parser, &node, first_child)
	if !spelled && kind == .Directive do spelled = parse_directive_spelling(parser, &node)
	if !spelled && !parse_parts(parser, &node, rule[start_index:]) {
		rule_tried(kind, false)
		return 0, false
	}
	rule_tried(kind, true)
	read_spelling_mark(parser, &node)
	node.end = u32(parser.position)
	id := add_node(parser.tree, node)
	// the node's own tokens learn its id; its children's already have theirs
	for &token in parser.tree.tokens[tokens_start:] do if token.node == TOKEN_OWNER do token.node = id
	return id, true
}

// Another way to write a kind (`call.pipe = first ' |> ' ...`) is tried before the usual one. `first_child` is the
// expression that came before; true when an alternate read the rest of `node` from there
parse_alternate_spelling :: proc(parser: ^Parser, node: ^Node, first_child: Node_Id) -> bool {
	if node.kind not_in parser.syntax.has_alternate do return false
	base_kind := parser.tree.nodes[first_child].kind
	for alternate in parser.syntax.alternates {
		if alternate.kind != node.kind do continue
		head := alternate.parts[0]
		if base_kind not_in (parser.base_grouped ? head.allow : head.bare) do continue
		state, before, saved_head := save(parser), node^, parser.head
		parser.head, parser.no_postfix = first_child, {node.kind}
		read := parse_parts(parser, node, alternate.parts[1:]) &&
			!(alternate.not_imported && names_import(parser.tree, first_child)) &&
			child_guards_hold(parser.tree, alternate, node^)
		parser.head, parser.no_postfix = saved_head, {}
		if !read {
			restore(parser, state)
			node^ = before
			continue
		}
		items := make([dynamic]Node_Id, 0, 4, context.temp_allocator)
		append(&items, first_child)
		for item in list_items(parser.tree, node.slots[head.slot]) do append(&items, item)
		node.slots[head.slot] = add_list(parser.tree, items[:])
		// a mark only where the writer chose a spelling the syntax would not have: the rest is the syntax's own doing
		if chosen := default_alternate(parser.tree, parser.syntax, node^); chosen == nil || chosen.name != alternate.name {
			node.spelling = intern(&parser.tree.atoms, alternate.name)
		}
		return true
	}
	return false
}

// a directive this syntax gives a spelling of its own (`directive.macro = ...`) is tried before the general one
parse_directive_spelling :: proc(parser: ^Parser, node: ^Node) -> bool {
	for override in parser.syntax.directives {
		state, before := save(parser), node^
		node.atom = intern(&parser.tree.atoms, override.name)
		if parse_parts(parser, node, override.parts) do return true
		restore(parser, state)
		node^ = before
	}
	return false
}

// `(call ...)~pipe`: which spelling the node was written in, in a syntax that keeps the mark
read_spelling_mark :: proc(parser: ^Parser, node: ^Node) {
	mark := parser.syntax.mark
	if mark == "" || !strings.has_prefix(parser.source[parser.position:], mark) do return
	start := parser.position + len(mark)
	end := start
	for end < len(parser.source) && is_word(parser.source[end]) do end += 1
	if end == start do return
	node.spelling = intern(&parser.tree.atoms, parser.source[start:end])
	parser.position = end
}

parse_parts :: proc(parser: ^Parser, node: ^Node, parts: []Syntax_Part) -> bool {
	for index := 0; index < len(parts); index += 1 {
		part := &parts[index] // not a copy: a part is large, and this runs for every part of every attempt
		ok := true
		switch part.kind {
		case .Literal:
			ok = match_literal(parser, part.text, node.kind, part.joined)
		case .Name, .Quoted, .Char, .Escaped, .Number, .Float:
			skip_space(parser)
			token_start := parser.position
			#partial switch part.kind {
			case .Name:    node.atom, ok = read_name(parser, node.kind)
			case .Quoted:  node.atom, ok = read_quoted(parser)
			case .Char:    node.atom, ok = read_char(parser)
			case .Escaped: node.atom, ok = read_escaped(parser)
			case .Number:  node.atom, ok = read_number(parser)
			case .Float:   node.atom, ok = read_float(parser)
			}
			if ok {
				kind, declaration := atom_token(node.kind, part.kind)
				record_token(parser, token_start, parser.position, kind, TOKEN_OWNER, declaration)
			}
		case .Slot:
			child: Node_Id
			saved_no_composite := parser.no_composite
			if node.kind in CLAUSE && part.allow & EXPRESSION != {} && parser.syntax.composite_clashes do parser.no_composite = true
			child, ok = parse_kinds(parser, part.allow, part.bare)
			parser.no_composite = saved_no_composite
			node.slots[part.slot] = u32(child)
		case .SlotList, .Tail:
			node.slots[part.slot], ok = parse_list(parser, part)
			if ok && node.slots[part.slot] == 0 && part.slot == 0 && node.kind in NEEDS_FIRST_ITEM {
				fail(parser, "a name")
				ok = false
			}
		case .Head:
			parser.head, ok = parse_kinds(parser, part.allow, part.bare)
		case .Newline:
			ok = match_newline(parser) || part.soft
		case .Indent, .Dedent:
		case .Optional:
			// with the group and then the rest, or else without it: `[result ' ' else 'void ']` reads
			// `int f()` and `void f()`, and a group that parsed can still be wrong for what follows
			group := parts[index + 1:][:part.length]
			rest := parts[index + 1 + int(part.length):]
			state, before := save(parser), node^
			if parse_parts(parser, node, group) && parse_parts(parser, node, rest) do return true
			restore(parser, state)
			node^ = before
			if part.text != "" && !match_literal(parser, part.text) do return false
			return parse_parts(parser, node, rest)
		}
		if !ok do return false
	}
	return true
}

WORD_BYTES := [256]bool{'a' ..= 'z' = true, 'A' ..= 'Z' = true, '0' ..= '9' = true, '_' = true}

is_word :: proc(character: u8) -> bool {
	return WORD_BYTES[character]
}

skip_space :: proc(parser: ^Parser) {
	zone(.Skip_Space)
	for parser.position < len(parser.source) {
		character := parser.source[parser.position]
		if character == ' ' ||
		   character == '\t' ||
		   character == '\r' ||
		   (character == '\n' && (parser.bracket_depth > 0 || parser.syntax.layout == .Free)) {
			parser.position += 1
		} else if len(parser.syntax.comment) > 0 &&
		   strings.has_prefix(parser.source[parser.position:], parser.syntax.comment) {
			comment_start := parser.position
			for parser.position < len(parser.source) && parser.source[parser.position] != '\n' do parser.position += 1
			record_token(parser, comment_start, len(strings.trim_right(parser.source[:parser.position], "\r")), .Comment)
		} else {
			break
		}
	}
}

// spaces, comments and blank lines, whatever the layout: before the file header and after the last declaration
skip_blank :: proc(parser: ^Parser) {
	for {
		skip_space(parser)
		if parser.position >= len(parser.source) || parser.source[parser.position] != '\n' do return
		parser.position += 1
	}
}

// `owner` is the kind of node the literal belongs to: an operator's symbols are highlighted, other punctuation isn't
match_literal :: proc(parser: ^Parser, text: string, owner := Node_Kind.None, joined := false) -> bool {
	zone(.Match_Literal)
	start := parser.position
	skip_space(parser)
	token_start := parser.position
	tokens_before := len(parser.tree.tokens)
	// runs of word or symbol characters matched so far, for highlighting
	run_start, run_end, run_is_word := -1, -1, false
	flush :: proc(parser: ^Parser, run_start, run_end: int, run_is_word: bool, owner: Node_Kind) {
		if run_start < 0 do return
		if run_is_word do record_token(parser, run_start, run_end, .Keyword)
		else if owner in BINARY || owner in UNARY || owner == .Assignment do record_token(parser, run_start, run_end, .Operator)
	}
	for index := 0; index < len(text); index += 1 {
		character := text[index]
		if character == ' ' {
			flush(parser, run_start, run_end, run_is_word, owner)
			run_start = -1
			skip_space(parser)
			continue
		}
		if run_start >= 0 && (parser.position != run_end || is_word(character) != run_is_word) {
			flush(parser, run_start, run_end, run_is_word, owner)
			run_start = -1
		}
		if run_start < 0 do run_start, run_is_word = parser.position, is_word(character)
		run_end = parser.position + 1
		matched := parser.position < len(parser.source) && parser.source[parser.position] == character
		if matched {
			parser.position += 1
			next_is_word := index + 1 < len(text) && is_word(text[index + 1])
			if is_word(character) {
				// "def" must not match "default"
				word_ends := !next_is_word && !joined
				matched = !word_ends || parser.position >= len(parser.source) || !is_word(parser.source[parser.position])
			} else if index + 1 == len(text) || text[index + 1] == ' ' || next_is_word {
				// and "<" must not match the start of "<-": a symbol ends where no longer one of the syntax goes on
				symbol_start := index
				for symbol_start > 0 && text[symbol_start - 1] != ' ' && !is_word(text[symbol_start - 1]) do symbol_start -= 1
				symbol := text[symbol_start:index + 1]
				rest := parser.source[parser.position - len(symbol):]
				for longer in parser.syntax.symbols {
					if len(longer) > len(symbol) && strings.has_prefix(longer, symbol) && strings.has_prefix(rest, longer) do matched = false
				}
			}
		}
		if !matched {
			resize(&parser.tree.tokens, tokens_before)
			parser.position = token_start
			fail(parser, text, true)
			parser.position = start
			return false
		}
	}
	flush(parser, run_start, run_end, run_is_word, owner)
	return true
}

match_newline :: proc(parser: ^Parser) -> bool {
	skip_space(parser)
	if parser.syntax.layout == .Free do return true
	if parser.position >= len(parser.source) || parser.source[parser.position] != '\n' {
		fail(parser, "a new line")
		return false
	}
	for parser.position < len(parser.source) && parser.source[parser.position] == '\n' {
		parser.position += 1
		skip_space(parser) // also skips blank and comment-only lines
	}
	return true
}

at_line_end :: proc(parser: ^Parser) -> bool {
	skip_space(parser)
	return(
		parser.syntax.layout == .Free ||
		parser.position >= len(parser.source) ||
		parser.source[parser.position] == '\n' \
	)
}

column :: proc(parser: ^Parser) -> int {
	line_start := parser.position
	for line_start > 0 && parser.source[line_start - 1] != '\n' do line_start -= 1
	return parser.position - line_start
}

read_name :: proc(parser: ^Parser, owner := Node_Kind.None) -> (Atom, bool) {
	skip_space(parser)
	start := parser.position
	for parser.position < len(parser.source) && is_word(parser.source[parser.position]) do parser.position += 1
	name := parser.source[start:parser.position]
	// a type's own spelling in this syntax (`double`) is the primitive's name in the tree (`f64`)
	if owner == .Type || owner == .Identifier {
		if canonical, skinned := parser.syntax.skin_names[name]; skinned do return intern(&parser.tree.atoms, canonical), true
	}
	if name == "" || (name[0] >= '0' && name[0] <= '9') || name in parser.syntax.reserved {
		parser.position = start
		fail(parser, "a name")
		return 0, false
	}
	return intern(&parser.tree.atoms, name), true
}

read_number :: proc(parser: ^Parser) -> (Atom, bool) {
	skip_space(parser)
	start := parser.position
	source := parser.source
	is_hexadecimal :: proc(character: u8) -> bool {return (character >= '0' && character <= '9') || (character >= 'a' && character <= 'f') || (character >= 'A' && character <= 'F')}
	if parser.position + 2 < len(source) && source[parser.position] == '0' && (source[parser.position + 1] == 'x' || source[parser.position + 1] == 'X') && is_hexadecimal(source[parser.position + 2]) {
		// `0x1F`: kept as written, every view spells it the same way
		parser.position += 2
		for parser.position < len(source) && is_hexadecimal(source[parser.position]) do parser.position += 1
	}
	for parser.position < len(source) && source[parser.position] >= '0' && source[parser.position] <= '9' do parser.position += 1
	// `12abc` is not a number followed by a name
	if parser.position == start || (parser.position < len(parser.source) && is_word(parser.source[parser.position])) {
		parser.position = start
		fail(parser, "a number")
		return 0, false
	}
	return intern(&parser.tree.atoms, parser.source[start:parser.position]), true
}

// `1.5`: a dot needs digits on both sides, so `0..<n` still starts with the integer 0
read_float :: proc(parser: ^Parser) -> (Atom, bool) {
	skip_space(parser)
	start := parser.position
	source := parser.source
	is_digit :: proc(source: string, position: int) -> bool {return position < len(source) && source[position] >= '0' && source[position] <= '9'}
	for is_digit(source, parser.position) do parser.position += 1
	if parser.position > start && is_digit(source, parser.position + 1) && source[parser.position] == '.' {
		parser.position += 1
		for is_digit(source, parser.position) do parser.position += 1
		if parser.position >= len(source) || !is_word(source[parser.position]) do return intern(&parser.tree.atoms, source[start:parser.position]), true
	}
	parser.position = start
	fail(parser, "a number")
	return 0, false
}

read_quoted :: proc(parser: ^Parser) -> (atom: Atom, ok: bool) {
	text := scan_quoted(parser) or_return
	return intern(&parser.tree.atoms, text), true
}

// `'a'`, `'\n'`, `'é'`: the text between the single quotes, as written
read_char :: proc(parser: ^Parser) -> (atom: Atom, ok: bool) {
	skip_space(parser)
	start := parser.position
	source := parser.source
	if parser.position >= len(source) || source[parser.position] != '\'' {
		fail(parser, "a character")
		return 0, false
	}
	parser.position += 1
	if !skip_quoted_text(parser, '\'') || parser.position == start + 1 {
		parser.position = start
		fail(parser, "a character")
		return 0, false
	}
	parser.position += 1
	return intern(&parser.tree.atoms, source[start + 1:parser.position - 1]), true
}

read_escaped :: proc(parser: ^Parser) -> (atom: Atom, ok: bool) {
	text := scan_quoted(parser) or_return
	unescaped := make([dynamic]u8, 0, len(text), parser.temporary)
	for index := 0; index < len(text); index += 1 {
		if text[index] == '\\' && index + 1 < len(text) do index += 1
		append(&unescaped, text[index])
	}
	return intern(&parser.tree.atoms, string(unescaped[:])), true
}

// moves up to the closing `quote` on this line, a backslash taking the next byte with it; false when the line ends first
skip_quoted_text :: proc(parser: ^Parser, quote: u8) -> bool {
	source := parser.source
	for parser.position < len(source) && source[parser.position] != quote && source[parser.position] != '\n' {
		if source[parser.position] == '\\' do parser.position += 1
		parser.position += 1
	}
	return parser.position < len(source) && source[parser.position] == quote
}

// the text between the quotes, escapes left as written
scan_quoted :: proc(parser: ^Parser) -> (string, bool) {
	skip_space(parser)
	start := parser.position
	if parser.position >= len(parser.source) || parser.source[parser.position] != '"' {
		fail(parser, "a string")
		return "", false
	}
	parser.position += 1
	if !skip_quoted_text(parser, '"') {
		fail(parser, "\"", true)
		parser.position = start
		return "", false
	}
	parser.position += 1
	return parser.source[start + 1:parser.position - 1], true
}

// the next byte after spaces and comments, without moving
peek_byte :: proc(parser: ^Parser) -> (next: u8, at_end: bool) {
	zone(.Peek_Byte)
	position, tokens := parser.position, len(parser.tree.tokens)
	skip_space(parser)
	parser.peeked = parser.position
	at_end = parser.position >= len(parser.source)
	if !at_end do next = parser.source[parser.position]
	parser.position = position
	resize(&parser.tree.tokens, tokens)
	return
}

// Whether the text at `ahead` cannot begin `kind`, from what its rule opens with: a literal, a name and then some text, a
// digit, a point and a digit. Only a shortcut: a failure that is reported is read again without it
cannot_start :: proc(parser: ^Parser, kind: Node_Kind, ahead: int) -> bool {
	syntax, source := parser.syntax, parser.source
	if lead := syntax.lead[kind]; lead != "" && !strings.has_prefix(source[ahead:], lead) do return true
	if after := syntax.lead_after_name[kind]; after != "" {
		end := ahead
		for end < len(source) && is_word(source[end]) do end += 1
		for end < len(source) && (source[end] == ' ' || source[end] == '\t') do end += 1
		if !strings.has_prefix(source[end:], after) do return true
	}
	if rule := syntax.rules[kind]; len(rule) > 0 && rule[0].kind == .Float {
		// digits, a point, a digit: the only way a number is a float
		end := ahead
		for end < len(source) && source[end] >= '0' && source[end] <= '9' do end += 1
		if end == ahead || end + 1 >= len(source) || source[end] != '.' || source[end + 1] < '0' || source[end + 1] > '9' do return true
	}
	if text := syntax.lead_in_line[kind]; text != "" && syntax.layout != .Free {
		end := strings.index_byte(source[ahead:], '\n')
		if !strings.contains(end < 0 ? source[ahead:] : source[ahead:ahead + end], text) do return true
	}
	if text := syntax.lead_type_then[kind]; text != "" {
		// a type is written with whatever the syntax likes (`[]int`, `Vec<i32>`, `{int}`): the text has to come
		// before the end of the line, an `=` or a `;`
		end := ahead
		for end < len(source) && source[end] != text[0] && source[end] != '\n' && source[end] != ';' && source[end] != '=' do end += 1
		if !strings.has_prefix(source[end:], text) do return true
	}
	return false
}

// one node of any kind in `bare`, or of any kind in `allow` inside the syntax's group
parse_kinds :: proc(parser: ^Parser, allow, bare: bit_set[Node_Kind]) -> (Node_Id, bool) {
	zone(.Parse_Kinds)
	if parser.depth >= MAX_NESTING {
		parser.too_deep = true
		return 0, false
	}
	parser.depth += 1
	defer parser.depth -= 1
	result: Node_Id
	found, grouped := false, false
	skip := parser.no_postfix
	parser.no_postfix = {}
	next, at_end := peek_byte(parser)
	candidates := bare & (parser.filter && !at_end ? parser.syntax.starts[next] : parser.syntax.plain)
	if parser.no_composite do candidates -= {.CompositeLiteral}
	ahead := parser.peeked
	for kind in candidates {
		if parser.filter && !at_end && cannot_start(parser, kind, ahead) do continue
		state := save(parser)
		if node_id, ok := parse_rule(parser, kind, 0); ok {
			result, found = node_id, true
			break
		}
		restore(parser, state)
	}
	if !found && parser.syntax.group_open != "" {
		state := save(parser)
		if match_literal(parser, parser.syntax.group_open) {
			saved_no_composite := parser.no_composite
			parser.no_composite = false
			inner, ok := parse_kinds(parser, allow, allow)
			parser.no_composite = saved_no_composite
			if ok && match_literal(parser, parser.syntax.group_close) {
				result, found, grouped = inner, true, true
			}
		}
		if !found do restore(parser, state)
	}
	if !found do return 0, false

	for again := true; again; {
		again = false
		next, at_end = peek_byte(parser)
		for kind in (bare - skip) & (parser.filter && !at_end ? parser.syntax.continues[next] : parser.syntax.postfix) {
			rule := parser.syntax.rules[kind]
			// `f x` is not a callee in Haskell, but `(f x)` is
			base_kind := parser.tree.nodes[result].kind
			// a kind with other ways to write it checks its base itself, for each of them
			if kind not_in parser.syntax.has_alternate && base_kind not_in (grouped ? rule[0].allow : rule[0].bare) do continue
			state := save(parser)
			skip_space(parser)
			before := parser.position
			saved_continue_at, saved_grouped := parser.continue_at, parser.base_grouped
			parser.continue_at, parser.base_grouped = before, grouped
			// a postfix rule that consumed nothing would apply forever
			node_id, ok := parse_rule(parser, kind, result)
			parser.continue_at, parser.base_grouped = saved_continue_at, saved_grouped
			if ok && parser.position > before {
				result, again, grouped = node_id, true, false
				break
			}
			restore(parser, state)
		}
	}
	return result, true
}

// Parses into the tree, after whatever it already holds. The diagnostics live in the tree's arena
// and their strings borrow from `source`: keep the source alive as long as them (tree_allocator is a
// good place for it). Nothing to free: tree_reset or tree_destroy takes everything
parse :: proc(tree: ^Tree, syntax: ^Syntax, source: string) -> (Node_Id, [dynamic]Diagnostic) {
	scratch := scratch_begin()
	defer scratch_end(scratch)
	parser := Parser {
		tree          = tree,
		syntax        = syntax,
		source        = source,
		indent_column = -1,
		continue_at   = -1,
		filter        = true,
		scratch       = make([dynamic]Node_Id, 0, 64, scratch.allocator),
		failed        = make(map[Memo_Key]u32, scratch.allocator),
		failures      = make([dynamic]Failure, scratch.allocator),
		temporary     = scratch.allocator,
		diagnostics   = make([dynamic]Diagnostic, tree_allocator(tree)),
	}
	tree.stats = {}
	tree.source = source
	before := save(&parser)
	// growing an array in an arena copies it, so make room for the whole parse up front:
	// roughly one node per 4 bytes of source, one list entry per 8
	reserve_soa(&tree.nodes, len(tree.nodes) + len(source) / 4 + 16)
	reserve(&tree.extra, len(tree.extra) + len(source) / 8 + 16)

	skip_blank(&parser)
	root, ok := parse_rule(&parser, .File, 0)
	if ok do attach_file_comment(&parser, root)
	skip_blank(&parser)
	if len(parser.diagnostics) > 0 || !ok || parser.position < len(source) {
		restore(&parser, before)
		tree.stats.reran, tree.stats.rerun_attempts = true, -parser.attempts // minus the first pass, added back below
		parser.filter, parser.fail_position, parser.expected_count, parser.continue_at = false, 0, 0, -1
		clear(&parser.failed)
		clear(&parser.failures) // what failed with the filter on may not fail without it
		skip_blank(&parser)
		root, ok = parse_rule(&parser, .File, 0)
		if ok do attach_file_comment(&parser, root)
	}
	tree.stats.rule_attempts = parser.attempts
	if tree.stats.reran do tree.stats.rerun_attempts += parser.attempts
	if parser.too_deep {
		clear(&parser.diagnostics)
		append(&parser.diagnostics, Diagnostic{code = .Too_Deep, start = 0, end = u32(min(len(source), 1))})
		return 0, parser.diagnostics
	}
	// a line that failed inside already says why
	if !ok && len(parser.diagnostics) == 0 do append(&parser.diagnostics, expected_diagnostic(&parser))

	skip_blank(&parser)
	if ok && parser.position < len(source) {
		token, _ := found_at(source, parser.position)
		append(&parser.diagnostics, Diagnostic{code = .Trailing_Text, start = u32(parser.position), end = u32(parser.position + len(token)), name = token})
	}
	return root, parser.diagnostics
}
