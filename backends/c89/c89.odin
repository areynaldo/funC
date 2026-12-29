// C89 backend: a checked tree in, one C89 translation unit out.
// Expects lang.check to have passed, and reads the types it left in tree.types;
// anything it still can't compile is reported as Unsupported.
//
// What each funC feature becomes (details in the other files of this package):
//   arrays        a struct holding the array, so they copy, pass and return like in funC
//   slices        a struct of pointer and length; `#soa` arrays a struct of one array per field
//   dynamic       a slice's struct with a capacity and the allocator it grows with; all zero is empty
//   allocators    a struct of two function pointers and some data; all zero is the heap, an arena is a block
//   unions        a struct of tag and C union; a value is stored into one by a generated function
//   literals      a generated function per literal shape (C89 has no compound literals)
//   generics      one procedure per instance, named `name__0`, `name__1`, ...
//   indexing      checked by a small generated function, unless inside `#no_bounds_check`
//   defer         the deferred statements are written out again at each way out of the block
package c89

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

import "../../lang"

// C keywords and the library names the generated code uses: a funC name that collides gets a `_`
C_RESERVED := [?]string {
	"auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum",
	"extern", "float", "for", "goto", "if", "int", "long", "register", "return", "short", "signed",
	"sizeof", "static", "struct", "switch", "typedef", "union", "unsigned", "void", "volatile", "while",
	"fputs", "putchar", "printf", "puts", "stdout", "stderr", "fprintf", "strcmp", "strlen", "memset",
	"exit", "calloc", "free", "NULL", "EOF", "FILE", "main",
}

C_OPERATORS := #partial [lang.Node_Kind]string {
	.Or = "||", .And = "&&", .Equal = "==", .NotEqual = "!=",
	.Less = "<", .LessEqual = "<=", .Greater = ">", .GreaterEqual = ">=",
	.Add = "+", .Subtract = "-", .Multiply = "*", .Divide = "/", .Remainder = "%",
	.BitOr = "|", .BitXor = "^", .BitAnd = "&", .ShiftLeft = "<<", .ShiftRight = ">>",
	.AddAssignment = "+=", .SubtractAssignment = "-=", .MultiplyAssignment = "*=", .DivideAssignment = "/=",
}

Generator :: struct {
	tree:                  ^lang.Tree,
	output:                strings.Builder, // prototypes, variables and procedures
	type_definitions:      strings.Builder, // typedefs, in the order C needs them: what a type holds comes first
	helper_definitions:    strings.Builder, // generated functions, after the types and before the procedures
	indentation:           int,
	declarations:          []lang.Node_Id,
	diagnostics:           ^[dynamic]lang.Diagnostic,
	temporary:             runtime.Allocator, // scratch: expressions and pieces of lines, gone when generate returns
	defined_types:         map[lang.Type]bool,
	defined_helpers:       map[string]bool,
	in_main:               bool,
	literals:              [dynamic]lang.Node_Id, // the procedure literals of the program: each is a static function of its own
	or_return_open:        lang.Node_Id, // the `or_return` whose check is written already, around the statement being written
	testing:               bool, // writing the tests' program: `main` is the runner
	foreign_names:         map[lang.Atom]string, // names that come from C headers, with the name C gives them: never renamed
	result_type:           lang.Type, // of the procedure being written
	bounds_checks:         bool, // off inside `#no_bounds_check`
	uses_string:           bool, // which headers the code turned out to need
	uses_standard_library: bool,
	defers:                [dynamic]Deferred, // the statements waiting to run when the blocks around end
	context_saves:         int, // how many times a block saved `context` to put it back at its end: the number in `funC_saved_context_N`
	emitting_defers:       bool, // the deferred statements are being written, at the end of a block or a way out of it
	break_mark:            int, // how many of them a `break` leaves behind, and a `continue`
	continue_mark:         int,
	literal_names:        map[lang.Node_Id]string, // the array behind each slice literal
	kept:                 [dynamic]Kept, // static names a program may never use: `-Werror` would reject them
	hoisted:              [dynamic]string, // declarations the procedure being written needs at its top: slice literals' storage
	// worked out once and kept, "" for not yet: a name or a type is asked for again at every use. Indexed by atom and by type
	c_names:              [dynamic]string,
	mangled_names:        [dynamic]string,
	c_types:              [dynamic]string,
}

// `text` kept at `index` of a cache that grows as needed
remember :: proc(cache: ^[dynamic]string, index: int, text: string) -> string {
	if index >= len(cache) do resize(cache, index + 64)
	cache[index] = text
	return text
}

Kept :: struct {
	name:     string,
	mentions: int, // how many times the declarations themselves name it
}

// the C source goes to `allocator`
// `testing` writes the `#test` procedures and a `main` that runs them; otherwise they are left out
generate :: proc(tree: ^lang.Tree, root: lang.Node_Id, diagnostics: ^[dynamic]lang.Diagnostic, allocator := context.allocator, testing := false) -> string {
	scratch := lang.scratch_begin()
	defer lang.scratch_end(scratch)
	storage := Generator {
		tree               = tree,
		output             = strings.builder_make(scratch.allocator),
		type_definitions   = strings.builder_make(scratch.allocator),
		helper_definitions = strings.builder_make(scratch.allocator),
		declarations       = lang.list_unwrapped(tree, tree.nodes[root].slots[0], scratch.allocator, without = "meta"),
		diagnostics        = diagnostics,
		temporary          = scratch.allocator,
		defined_types      = make(map[lang.Type]bool, scratch.allocator),
		defined_helpers    = make(map[string]bool, scratch.allocator),
		defers             = make([dynamic]Deferred, scratch.allocator),
		hoisted            = make([dynamic]string, scratch.allocator),
		kept               = make([dynamic]Kept, scratch.allocator),
		literal_names      = make(map[lang.Node_Id]string, scratch.allocator),
		c_names            = make([dynamic]string, scratch.allocator),
		mangled_names      = make([dynamic]string, scratch.allocator),
		c_types            = make([dynamic]string, scratch.allocator),
		bounds_checks      = true,
		testing            = testing,
	}
	generator := &storage
	tests := select_declarations(generator, root)
	find_literals(generator)
	find_foreign_names(generator, root)
	write_types(generator)
	procedures := find_procedures(generator)
	write_prototypes(generator, procedures[:])
	write_file_variables(generator)
	write_procedures(generator, procedures[:])
	if testing do write_test_runner(generator, tests[:])
	write_keep_function(generator)
	return assemble(generator, root, allocator)
}

// The declarations that go in the output, and the `#test` procedures among all. A program leaves its tests out; the
// tests' program leaves out the program's own `main`
select_declarations :: proc(generator: ^Generator, root: lang.Node_Id) -> (tests: [dynamic]lang.Node_Id) {
	tree := generator.tree
	tests = make([dynamic]lang.Node_Id, generator.temporary)
	for item in lang.list_items(tree, tree.nodes[root].slots[0]) {
		if lang.has_directive(tree, item, "test") do append(&tests, lang.unwrap(tree, item))
	}
	kept := make([dynamic]lang.Node_Id, generator.temporary)
	for declaration in generator.declarations {
		is_test := slice.contains(tests[:], declaration)
		if (is_test && !generator.testing) || (generator.testing && !is_test && is_main(generator, declaration)) do continue
		append(&kept, declaration)
	}
	generator.declarations = kept[:]
	return
}

// every procedure literal of the program is a static function of its own
find_literals :: proc(generator: ^Generator) {
	tree := generator.tree
	generator.literals = make([dynamic]lang.Node_Id, generator.temporary)
	for index in 1 ..< len(tree.nodes) {
		// a literal in a generic procedure that was never instantiated has no type: only its copies are written
		if tree.nodes[index].kind == .ProcedureLiteral && tree.types[index] != lang.TYPE_INVALID do append(&generator.literals, lang.Node_Id(index))
	}
}

// what `#foreign` declarations are called in C
find_foreign_names :: proc(generator: ^Generator, root: lang.Node_Id) {
	tree := generator.tree
	generator.foreign_names = make(map[lang.Atom]string, generator.temporary)
	for item in lang.list_items(tree, tree.nodes[root].slots[0]) {
		arguments := lang.directive_arguments(tree, item, "foreign")
		if len(arguments) == 0 do continue
		atom := tree.nodes[lang.unwrap(tree, item)].atom
		generator.foreign_names[atom] = lang.atom_text(tree, tree.nodes[arguments[len(arguments) - 1]].atom) if len(arguments) == 2 else lang.atom_text(tree, atom)
	}
}

// Types first. Structs and unions can be named before they are defined, so pointers to them work in any order
write_types :: proc(generator: ^Generator) {
	tree := generator.tree
	for declaration in generator.declarations {
		node := tree.nodes[declaration]
		#partial switch node.kind {
		case .StructDeclaration, .UnionDeclaration:
			if .Foreign in node.flags || lang.is_generic_record(tree, declaration) do continue // declared by its header, or only a template
			fmt.sbprintf(&generator.type_definitions, "typedef struct %s %s;\n", c_name(generator, node.atom), c_name(generator, node.atom))
		case .EnumDeclaration:
			define_type(generator, tree.types[declaration])
		}
	}
	// what generic structs and unions were instantiated as: named first like the others, so they can point at themselves
	for instance in tree.instances do if is_record_declaration(tree, instance.declaration) {
		name := declaration_name(generator, instance.declaration)
		fmt.sbprintf(&generator.type_definitions, "typedef struct %s %s;\n", name, name)
	}
	for declaration in generator.declarations {
		#partial switch tree.nodes[declaration].kind {
		case .StructDeclaration, .UnionDeclaration: if !lang.is_generic_record(tree, declaration) do define_type(generator, tree.types[declaration])
		}
	}
	for instance in tree.instances do if is_record_declaration(tree, instance.declaration) do define_type(generator, tree.types[instance.declaration])
}

is_record_declaration :: proc(tree: ^lang.Tree, declaration: lang.Node_Id) -> bool {
	kind := tree.nodes[declaration].kind
	return kind == .StructDeclaration || kind == .UnionDeclaration
}

// the procedures declared, and the instances of the generic ones
find_procedures :: proc(generator: ^Generator) -> [dynamic]lang.Node_Id {
	tree := generator.tree
	procedures := make([dynamic]lang.Node_Id, generator.temporary)
	for declaration in generator.declarations {
		node := tree.nodes[declaration]
		if node.kind == .FunctionDeclaration && !lang.is_generic(tree, declaration) && .Foreign not_in node.flags do append(&procedures, declaration)
	}
	for instance in tree.instances do if !is_record_declaration(tree, instance.declaration) do append(&procedures, instance.declaration)
	return procedures
}

// C89 wants everything declared before use: prototypes, then variables, then bodies
write_prototypes :: proc(generator: ^Generator, procedures: []lang.Node_Id) {
	wrote_prototype := false
	for procedure in procedures {
		if is_main(generator, procedure) do continue
		if !wrote_prototype do write(generator, "\n")
		write(generator, "%s;\n", signature(generator, procedure))
		append(&generator.kept, Kept{procedure_name(generator, procedure), 2})
		wrote_prototype = true
	}
	for literal in generator.literals {
		if !wrote_prototype do write(generator, "\n")
		write(generator, "%s;\n", literal_signature(generator, literal))
		append(&generator.kept, Kept{literal_name(generator, literal), 2})
		wrote_prototype = true
	}
}

write_file_variables :: proc(generator: ^Generator) {
	wrote_variable := false
	for declaration in generator.declarations {
		node := generator.tree.nodes[declaration]
		#partial switch node.kind {
		case .VariableDeclaration, .TypedVariable, .ConstantDeclaration:
			if .Foreign in node.flags do continue // the header has it
			if !wrote_variable do write(generator, "\n")
			wrote_variable = file_variable(generator, declaration) || wrote_variable
		case .Unparsed:
			unsupported(generator, declaration, "this line didn't parse, fix it before compiling")
		}
	}
}

write_procedures :: proc(generator: ^Generator, procedures: []lang.Node_Id) {
	tree := generator.tree
	for procedure in procedures {
		generator.in_main = is_main(generator, procedure)
		generator.result_type = tree.types[procedure]
		write_procedure(generator, procedure, generator.in_main ? "int main(void)" : signature(generator, procedure))
	}
	for literal in generator.literals {
		generator.in_main = false
		generator.result_type = lang.type_element(tree, tree.types[literal])
		write_procedure(generator, literal, literal_signature(generator, literal))
	}
}

// a static name nothing uses (or that only itself calls) is an error under -Werror: this mentions each one
write_keep_function :: proc(generator: ^Generator) {
	if len(generator.kept) == 0 do return
	write(generator, "\n/* every procedure and variable, so a program may leave some unused */\nvoid funC_keep(void)\n{{\n")
	for kept in generator.kept do write(generator, "    (void)%s;\n", kept.name)
	write(generator, "}}\n")
}

// The pieces in the order C needs them. Headers last: only now is it known what's used
assemble :: proc(generator: ^Generator, root: lang.Node_Id, allocator: runtime.Allocator) -> string {
	tree := generator.tree
	result := strings.builder_make(allocator)
	fmt.sbprintf(&result, "/* generated by funC from package %s */\n#include <stdio.h>\n", lang.atom_text(tree, tree.nodes[root].atom))
	// the headers of what the program takes from C libraries, once each
	headers := make([dynamic]string, generator.temporary)
	for item in lang.list_items(tree, tree.nodes[root].slots[0]) {
		arguments := lang.directive_arguments(tree, item, "foreign")
		if len(arguments) == 0 do continue
		header := lang.atom_text(tree, tree.nodes[arguments[0]].atom)
		if !slice.contains(headers[:], header) {
			append(&headers, header)
			fmt.sbprintf(&result, "#include \"%s\"\n", header)
		}
	}
	if generator.uses_standard_library do strings.write_string(&result, "#include <stdlib.h>\n")
	if generator.uses_string do strings.write_string(&result, "#include <string.h>\n")
	if strings.builder_len(generator.type_definitions) > 0 do fmt.sbprintf(&result, "\n%s", strings.to_string(generator.type_definitions))
	if strings.builder_len(generator.helper_definitions) > 0 do fmt.sbprintf(&result, "\n%s", strings.to_string(generator.helper_definitions))
	strings.write_string(&result, strings.to_string(generator.output))
	return strings.to_string(result)
}

write :: proc(generator: ^Generator, format: string, args: ..any) {
	fmt.sbprintf(&generator.output, format, ..args)
}

line :: proc(generator: ^Generator, format: string, args: ..any) {
	for _ in 0 ..< generator.indentation do strings.write_string(&generator.output, "    ")
	fmt.sbprintf(&generator.output, format, ..args)
	strings.write_byte(&generator.output, '\n')
}

temporary :: proc(generator: ^Generator, format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = generator.temporary)
}

// `{` and the lines after it one level deeper, until the matching close_scope
open_scope :: proc(generator: ^Generator) {
	line(generator, "{{")
	generator.indentation += 1
}

close_scope :: proc(generator: ^Generator) {
	generator.indentation -= 1
	line(generator, "}}")
}

unsupported :: proc(generator: ^Generator, node: lang.Node_Id, detail: string) {
	nodes := generator.tree.nodes
	append(generator.diagnostics, lang.Diagnostic{code = .Unsupported, start = nodes[node].start, end = nodes[node].end, detail = detail})
}

is_main :: proc(generator: ^Generator, declaration: lang.Node_Id) -> bool {
	node := generator.tree.nodes[declaration]
	return node.kind == .FunctionDeclaration && lang.atom_text(generator.tree, node.atom) == "main"
}

// the name C gives it: the header's for a foreign name, with a `_` after it when it is a C keyword
c_name :: proc(generator: ^Generator, atom: lang.Atom) -> string {
	if int(atom) < len(generator.c_names) && generator.c_names[atom] != "" do return generator.c_names[atom]
	name := lang.atom_text(generator.tree, atom)
	if c_name_of, is_foreign := generator.foreign_names[atom]; is_foreign do return remember(&generator.c_names, int(atom), c_name_of)
	for reserved in C_RESERVED do if name == reserved {
		return remember(&generator.c_names, int(atom), strings.concatenate({name, "_"}, generator.temporary))
	}
	return remember(&generator.c_names, int(atom), name)
}

// An instance of a generic procedure, struct or union is `name__0`, `name__1`: told apart by where it is in tree.instances.
// (Its own name in the tree is how it is written, `Pair(i32, f32)`, which C can't have.)
declaration_name :: proc(generator: ^Generator, declaration: lang.Node_Id) -> string {
	tree := generator.tree
	for instance, index in tree.instances do if instance.declaration == declaration {
		return temporary(generator, "%s__%d", c_name(generator, tree.nodes[instance.generic].atom), index)
	}
	return c_name(generator, tree.nodes[declaration].atom)
}

procedure_name :: proc(generator: ^Generator, declaration: lang.Node_Id) -> string {
	return declaration_name(generator, declaration)
}

// `static long fib(long n)`
signature :: proc(generator: ^Generator, procedure: lang.Node_Id) -> string {
	tree := generator.tree
	return temporary(generator, "static %s%s(%s)", c_type(generator, tree.types[procedure]), procedure_name(generator, procedure), parameter_list(generator, procedure))
}

// `long n, const char *text`, or `void` when there are none; for a procedure or a procedure literal
parameter_list :: proc(generator: ^Generator, procedure: lang.Node_Id) -> string {
	tree := generator.tree
	parameters := lang.list_items(tree, tree.nodes[procedure].slots[0])
	if len(parameters) == 0 do return "void"
	builder := strings.builder_make(generator.temporary)
	for parameter, index in parameters {
		if index > 0 do strings.write_string(&builder, ", ")
		fmt.sbprintf(&builder, "%s%s", c_type(generator, tree.types[parameter]), c_name(generator, tree.nodes[parameter].atom))
	}
	return strings.to_string(builder)
}

// ---- file-scope variables ----

// `x := 1`, `x: [4]int`, `LIMIT :: 10`. False when nothing was written
file_variable :: proc(generator: ^Generator, declaration: lang.Node_Id) -> bool {
	tree := generator.tree
	node := tree.nodes[declaration]
	type := tree.types[declaration]
	storage := node.kind == .ConstantDeclaration ? "static const " : "static "
	value_node := declared_value(generator, declaration)
	if value_node == 0 {
		write(generator, "%s%s%s;\n", storage, c_type(generator, type), c_name(generator, node.atom))
		append(&generator.kept, Kept{c_name(generator, node.atom), 1})
		return true
	}
	// a file-scope initializer must be a constant: names are replaced by what they hold
	text, ok := constant(generator, value_node, 0, bare = true)
	if !ok do return false
	write(generator, "%s%s%s = %s;\n", storage, c_type(generator, type), c_name(generator, node.atom), text)
	append(&generator.kept, Kept{c_name(generator, node.atom), 1})
	return true
}

// the expression a variable or constant starts out as; 0 for `x: int`
declared_value :: proc(generator: ^Generator, declaration: lang.Node_Id) -> lang.Node_Id {
	node := generator.tree.nodes[declaration]
	return lang.Node_Id(node.kind == .TypedVariable ? node.slots[1] : node.slots[0])
}

// how many bytes a string literal comes to: each escape (`\n`, `\\`, `\x41`, `\101`) is one
c_escaped_length :: proc(text: string) -> int {
	count := 0
	for index := 0; index < len(text); count += 1 {
		if text[index] != '\\' || index + 1 >= len(text) {
			index += 1
			continue
		}
		index += 2
		switch text[index - 1] {
		case 'x':
			for index < len(text) && (text[index] >= '0' && text[index] <= '9' || text[index] >= 'a' && text[index] <= 'f' || text[index] >= 'A' && text[index] <= 'F') do index += 1
		case '0' ..= '7':
			for digits := 1; digits < 3 && index < len(text) && text[index] >= '0' && text[index] <= '7'; digits += 1 do index += 1
		}
	}
	return count
}

// the file-scope variable or constant a name refers to
find_variable :: proc(generator: ^Generator, name: string) -> (lang.Node_Id, bool) {
	for declaration in generator.declarations {
		node := generator.tree.nodes[declaration]
		#partial switch node.kind {
		case .VariableDeclaration, .ConstantDeclaration, .TypedVariable:
			if lang.atom_text(generator.tree, node.atom) == name && declared_value(generator, declaration) != 0 do return declaration, true
		}
	}
	return 0, false
}

// An expression C89 accepts at file scope or as a `case` label: literals and operators, with names replaced
// by their values. `bare` leaves off the outermost parentheses
constant :: proc(generator: ^Generator, expression: lang.Node_Id, depth: int, bare := false) -> (text: string, ok: bool) {
	tree := generator.tree
	node := tree.nodes[expression]
	open, close := bare ? "" : "(", bare ? "" : ")"
	#partial switch node.kind {
	case .StringLiteral:
		// a string is its bytes and their count: written as an initializer
		text := lang.atom_text(tree, node.atom)
		return temporary(generator, "{{\"%s\", %dL}", text, c_escaped_length(text)), true
	case .IntegerLiteral, .FloatLiteral:
		return value(generator, expression, true), true
	case .Identifier:
		name := lang.atom_text(tree, node.atom)
		if name == "true" || name == "false" || name == "nil" do return value(generator, expression, true), true
		if declaration, found := find_variable(generator, name); found && depth < 64 {
			return constant(generator, declared_value(generator, declaration), depth + 1, bare)
		}
	case .CompositeLiteral:
		// a struct of constants is an initializer: `{230, 41, 55, 255}`. C89 has no way to name a field in one,
		// so the values go in field order, and a field that isn't given is 0
		type := tree.types[expression]
		if lang.underlying_kind(tree, type) != .Struct do break
		members := lang.type_members(tree, lang.underlying(tree, type))
		parts := make([]string, len(members), generator.temporary)
		for &part in parts do part = "0"
		for element, index in lang.list_items(tree, node.slots[1]) {
			field := lang.literal_field(tree, members, element, index)
			if field < 0 || field >= len(members) do break
			parts[field] = constant(generator, lang.literal_element_value(tree, element), depth + 1, bare = true) or_return
		}
		return temporary(generator, "{{%s}", strings.join(parts, ", ", generator.temporary)), true
	case .ProcedureLiteral:
		return literal_name(generator, expression), true // a function's address is a constant
	case .Selector:
		if lang.type_kind(tree, tree.types[node.slots[0]]) == .Enum do return value(generator, expression, true), true
	case .Negate, .Not, .BitNot:
		operand := constant(generator, lang.Node_Id(node.slots[0]), depth) or_return
		return temporary(generator, "%s%s%s%s", open, node.kind == .Negate ? "-" : node.kind == .Not ? "!" : "~", operand, close), true
	case:
		// strings compare with strcmp, which is a call: not a constant
		if node.kind in lang.BINARY && node.kind != .In && lang.underlying_kind(tree, tree.types[node.slots[0]]) != .String {
			left := constant(generator, lang.Node_Id(node.slots[0]), depth) or_return
			right := constant(generator, lang.Node_Id(node.slots[1]), depth) or_return
			return temporary(generator, "%s%s %s %s%s", open, left, C_OPERATORS[node.kind], right, close), true
		}
	}
	unsupported(generator, expression, "a file-scope variable or a `case` must be worked out without calls: literals, operators and constants")
	return "", false
}

// `main` of the tests' program: each `#test` in turn, then what failed. The exit code is the number of failed tests
write_test_runner :: proc(generator: ^Generator, tests: []lang.Node_Id) {
	tree := generator.tree
	helper(generator, "funC_failures", "static long funC_failures = 0;\n")
	write(generator, "\nint main(void)\n{{\n    long failed_tests = 0;\n    long before;\n")
	for test in tests {
		name := lang.atom_text(tree, tree.nodes[test].atom)
		write(generator, "    before = funC_failures;\n    %s();\n", procedure_name(generator, test))
		write(generator, "    if (funC_failures != before) {{ failed_tests += 1; printf(\"FAIL %s\\n\"); }} else printf(\"ok   %s\\n\");\n", name, name)
	}
	write(generator, "    printf(\"%%ld of %%d tests passed\\n\", (long)%d - failed_tests, %d);\n    return failed_tests > 0;\n}}\n", len(tests), len(tests))
}

// one procedure: its signature, then its body
write_procedure :: proc(generator: ^Generator, procedure: lang.Node_Id, header: string) {
	tree := generator.tree
	write(generator, "\n%s\n", header)
	// a parameter that's never used is no reason for the C compiler to complain
	unused := make([dynamic]string, generator.temporary)
	for parameter in lang.list_items(tree, tree.nodes[procedure].slots[0]) {
		append(&unused, temporary(generator, "(void)%s;", c_name(generator, tree.nodes[parameter].atom)))
	}
	body := lang.Node_Id(tree.nodes[procedure].slots[1])
	// the body is written aside first: what it needs declared at its top is only known once it's done
	finished := generator.output
	generator.output = strings.builder_make(generator.temporary)
	clear(&generator.hoisted)
	braces(generator, lang.list_items(tree, tree.nodes[body].slots[0]), ..unused[:])
	text := strings.to_string(generator.output)
	generator.output = finished
	opening := strings.index_byte(text, '\n') + 1
	write(generator, "%s", text[:opening])
	for declaration in generator.hoisted do write(generator, "    %s\n", declaration)
	write(generator, "%s", text[opening:])
}

// the name of the static function behind a procedure literal
literal_name :: proc(generator: ^Generator, literal: lang.Node_Id) -> string {
	for candidate, index in generator.literals do if candidate == literal do return temporary(generator, "funC_literal_%d", index)
	return "funC_literal"
}

literal_signature :: proc(generator: ^Generator, literal: lang.Node_Id) -> string {
	tree := generator.tree
	return temporary(generator, "static %s%s(%s)", c_type(generator, lang.type_element(tree, tree.types[literal])), literal_name(generator, literal), parameter_list(generator, literal))
}
