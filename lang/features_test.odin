#+build !js
package lang

import "core:strings"
import "core:testing"

// one program that uses every language feature, stored as a tree: examples/showcase.func
SHOWCASE_FILE :: #load("../examples/showcase.func", string)

// as git may have checked it out with Windows line endings, and a file ends with a line break
showcase :: proc() -> string {
	text, _ := strings.replace_all(SHOWCASE_FILE, "\r\n", "\n", context.temp_allocator)
	return strings.trim_right_space(text)
}

@(test)
test_showcase_checks :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("func"), showcase())
	check(&tree, file, &diagnostics)
	for diagnostic in diagnostics do testing.expectf(t, false, "unexpected: %s", diagnostic_message(diagnostic))
	// maximum for int and f64, swap for int, smallest for int, swap_pair for a pair of i32 and f32; and the types:
	// Pair(i32, f32), Pair(f32, i32), Pair(u8, bool), Pair(i32, Pair(u8, bool)), Buffer(4), Maybe(i32)
	testing.expect_value(t, len(tree.instances), 11)
}

@(test)
test_showcase_in_every_syntax :: proc(t: ^testing.T) {
	for candidate in syntaxes {
		tree: Tree
		tree_init(&tree)
		defer tree_destroy(&tree)
		file, _ := parse(&tree, syntax("func"), showcase())
		view := print_tree(&tree, candidate, file, context.temp_allocator)
		view_file, view_diagnostics := parse(&tree, candidate, view)
		testing.expectf(t, len(view_diagnostics) == 0, "%s: %s\n%s", candidate.name, len(view_diagnostics) > 0 ? diagnostic_message(view_diagnostics[0]) : "", view)
		testing.expectf(t, print_tree(&tree, syntax("func"), view_file, context.temp_allocator) == showcase(), "%s view didn't round-trip", candidate.name)
	}
}

// what the Odin view of a feature looks like, and that it reads back as the same tree
@(test)
test_feature_views :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"x: [4]int", `(typed_var "x" (array (int 4) (type "i32")))`},
		{"x: #soa[4]Point", `(typed_var "x" (soa_array (int 4) (type "Point")))`},
		{"x: ^[]f32 = nil", `(typed_var "x" (pointer (slice (type "f32"))) (id "nil"))`},
		{"x: proc(int, bool) -> int", `(typed_var "x" (proc_type ((type "i32") (type "bool")) (type "i32")))`},
		{"a[i + 1].x = b[:n]", `(assign (select (index (id "a") (add (id "i") (int 1))) "x") (slice_of (id "b") _ (id "n")))`},
		{"p^.x += 1.5", `(add_assign (select (deref (id "p")) "x") (float 1.5))`},
		{"y := &p.x", `(var "y" (address (select (id "p") "x")))`},
		{"f := Point{1, 2}", `(var "f" (literal (type "Point") (int 1) (int 2)))`},
		{"f := a | b & ~c << 2", `(var "f" (bit_or (id "a") (shl (bit_and (id "b") (bit_not (id "c"))) (int 2))))`},
		{"f := A in set", `(var "f" (in (id "A") (id "set")))`},
		{"x: [dynamic]^int", `(typed_var "x" (dynamic_array (pointer (type "i32"))))`},
		{"x := [dynamic]int{1, 2}", `(var "x" (literal (dynamic_array (type "i32")) (int 1) (int 2)))`},
		{"append(&x, 1)", `(expr (call (id "append") (address (id "x")) (int 1)))`},
		{"defer free(p)", `(defer (expr (call (id "free") (id "p"))))`},
	}
	for test_case in cases {
		tree: Tree
		tree_init(&tree)
		defer tree_destroy(&tree)
		source := strings.concatenate({"package main\nmain :: proc() {\n    ", test_case[0], "\n}"}, context.temp_allocator)
		file, diagnostics := parse(&tree, syntax("odin"), source)
		testing.expectf(t, len(diagnostics) == 0, "%s: %s", test_case[0], len(diagnostics) > 0 ? diagnostic_message(diagnostics[0]) : "")
		func := print_tree(&tree, syntax("func"), file, context.temp_allocator)
		testing.expectf(t, strings.contains(func, test_case[1]), "%s became\n%s", test_case[0], func)
		testing.expectf(t, print_tree(&tree, syntax("odin"), file, context.temp_allocator) == source, "%s printed differently", test_case[0])
	}
}

// `x {` after a name starts a block, not a literal: only parentheses make `Point{...}` there
@(test)
test_literal_in_a_header :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	_, diagnostics := parse(&tree, syntax("odin"), `package main
main :: proc() {
    if a == b {
        return
    }
    for i in 0..<n {
        return
    }
    if a == (Point{1, 2}) {
        return
    }
}`)
	testing.expect_value(t, len(diagnostics), 0)
}

ERRORS :: `package main
import "core:fmt"

Point :: struct {x: int, y: int}
Color :: enum {Red, Green}
Flag :: enum {A, B}
Flags :: bit_set[Flag]
Shape :: union {Point, int}
Number :: distinct int
Twice :: proc(int) -> int

double :: proc(a: int) -> int {
    return a * 2
}

generic :: proc(a: $T, b: T) -> T {
    return a
}

main :: proc() {
    numbers: [3]int
    numbers[3] = 1
    numbers[1.5] = 2
    point := Point{1, 2, 3}
    point.z = 1
    color := Color.Blue
    count: int = "text"
    ratio: f32 = 1
    ratio = ratio + count
    flags := Flags{Color.Red}
    shape: Shape = 1.5
    meters: Number = 1
    total := meters + 1
    callback: Twice = double
    callback = "no"
    fmt.println(point)
    fmt.println(generic(1, "two"))
    value := nil
    pointer: ^int = 5
    pointer.x = 1
    break
    for i in 0..<"ten" {
        continue
    }
    switch point {
    case 1:
        fmt.println(1)
    }
    switch shape in count {
    case int:
        fmt.println(2)
    }
    switch color {
    case Color.Red:
        fmt.println(3)
    case count:
        fmt.println(4)
    }
    free(count)
    len(5)
    n := Number(point)
    defer count = 2
    defer return
}`

@(test)
test_feature_errors :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("odin"), ERRORS)
	testing.expect_value(t, len(diagnostics), 0)
	check(&tree, file, &diagnostics)
	expected := []string {
		"index 3 is out of range: `numbers` has 3 elements",
		"an index must be an integer, not `f64`",
		"too many values: `Point` holds 2",
		"`Point` has no field `z`",
		"enum `Color` has no member `Blue`",
		"mismatched types",
		"adding needs two `f32` values, got `f32` and `int`",
		"value 1 is `Color`, but `Flags` needs `Flag`",
		"mismatched types",
		"mismatched types",
		"`fmt.println` can't print `Point`",
		"argument 2 of `generic` must be `int`, not `string`",
		"`nil` has no type of its own: write the type, like `p: ^int`",
		"mismatched types",
		"`pointer` has no members: only packages, structs and enums have them",
		"`break` needs a loop or a `switch` around it",
		"a range needs two integers of the same type, got `int` and `string`",
		"a `switch` goes over an integer, a bool or an enum, not `Point`",
		"this `case` is `int`, but the `switch` is on `Point`",
		"this `switch` goes over the variants of a union, not `int`",
		"this `case` is `int`, but the `switch` is on `Color`",
		"`free` takes a pointer, not `int`",
		"`int` has no length",
		"can't convert `Point` to `Number`",
		"`defer` takes a call or an assignment",
	}
	messages := make([dynamic]string, context.temp_allocator)
	for diagnostic in diagnostics do append(&messages, diagnostic_text(diagnostic, syntax("odin")))
	testing.expectf(t, len(messages) == len(expected), "got %v", messages[:])
	for want, index in expected do if index < len(messages) do testing.expect_value(t, messages[index], want)
}

MEMORY_ERRORS :: `package main
import "core:fmt"

main :: proc() {
    items: [dynamic]int
    append(items, 1)
    append(&items, "text")
    append(&items)
    pop(5)
    clear(&items, 1)
    count := cap([]int{1})
    delete(items, heap_allocator())
    made := make([dynamic]int, "big")
    slice := make([]int)
    slice = make([]int, heap_allocator())
    other := make(int, 3)
    memory := new(int, 5)
    free(memory, 1)
    arena := arena_allocator("small")
    arena_reset(items)
    fmt.println(arena)
    alloc: Allocator = nil
    same := arena == arena
    literal := []int{1, "two"}
    nothing: [dynamic]int = 5
}`

@(test)
test_memory_errors :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("odin"), MEMORY_ERRORS)
	testing.expect_value(t, len(diagnostics), 0)
	check(&tree, file, &diagnostics)
	expected := []string {
		"`append` takes a pointer to a dynamic array, like `&numbers`",
		"this dynamic array holds `int`, not `string`",
		"`append` takes at least 2 arguments, got 1",
		"`pop` takes a pointer to a dynamic array, like `&numbers`",
		"`clear` takes 1 argument, got 2",
		"only a dynamic array has a capacity, not `[]int`",
		"a dynamic array remembers the allocator it was made with",
		"expected the capacity (an integer) or an allocator, not `string`",
		"`make` needs the length of the slice, like `make([]int, 8)`",
		"expected the length (an integer) or an allocator, not `Allocator`",
		"`make` builds a slice, a dynamic array or a map, like `make([]int, 8)`, not `int`",
		"an `Allocator` is expected here, not `int`",
		"an `Allocator` is expected here, not `int`",
		"the size of an arena is an integer, not `string`",
		"an `Allocator` is expected here, not `[dynamic]int`",
		"`fmt.println` can't print `Allocator`",
		"mismatched types",
		"`Allocator` can't be compared: compare its parts",
		"value 2 is `string`, but `[]int` needs `int`",
		"mismatched types",
	}
	messages := make([dynamic]string, context.temp_allocator)
	for diagnostic in diagnostics do append(&messages, diagnostic_text(diagnostic, syntax("odin")))
	testing.expectf(t, len(messages) == len(expected), "got %v", messages[:])
	for want, index in expected do if index < len(messages) do testing.expect_value(t, messages[index], want)
}

// directives and named literal fields: what the checker says when they're misused
LANGUAGE_ERRORS :: `package main

Point :: struct { x: int, y: int }
LENGTH :: 4
#assert(LENGTH > 8, "too short")
#assert(LENGTH == 4)
#assert(count > 1)
#unknown(1)
#assert(1, 2, 3)

main :: proc() {
    a := Point{y = 1, x = 2}
    b := Point{z = 1}
    c := Point{x = 1, x = 2}
    d := []int{x = 1}
    #assert(false)
    items: [dynamic]int
    inject_at(&items, "no", 1)
    reserve(&items, 2.5)
    append(&items, 1, 2, "three")
}`

@(test)
test_language_errors :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("odin"), LANGUAGE_ERRORS)
	testing.expect_value(t, len(diagnostics), 0)
	check(&tree, file, &diagnostics)
	expected := []string {
		"too short",
		"`count` is not defined",
		"`#assert` needs a condition that is known at compile time",
		"unknown directive `#unknown`",
		"`assert` takes 1 to 2 arguments, got 3",
		"`Point` has no field `z`",
		"the field `x` is set twice",
		"only a struct has fields to name, not `[]int`",
		"assertion failed",
		"`inject_at` takes an integer here, not `string`",
		"`reserve` takes an integer here, not `f64`",
		"this dynamic array holds `int`, not `string`",
	}
	messages := make([dynamic]string, context.temp_allocator)
	for diagnostic in diagnostics do append(&messages, diagnostic_text(diagnostic, syntax("odin")))
	testing.expectf(t, len(messages) == len(expected), "got %v", messages[:])
	for want, index in expected do if index < len(messages) do testing.expect_value(t, messages[index], want)
}

// a syntax can spell the primitive types its own way, and reads them back as the primitives
@(test)
test_type_spellings :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, _ := parse(&tree, syntax("odin"), "package main\nmain :: proc() {\n    a: f64 = 1.5\n    b := u8(2)\n    c: i64 = 3\n}")
	c_view := print_tree(&tree, syntax("c"), file, context.temp_allocator)
	testing.expect(t, strings.contains(c_view, "double"), c_view)
	testing.expect(t, strings.contains(c_view, "uint8_t(2)"), c_view)
	back, diagnostics := parse(&tree, syntax("c"), c_view)
	testing.expect_value(t, len(diagnostics), 0)
	testing.expect_value(t, print_tree(&tree, syntax("odin"), back, context.temp_allocator), print_tree(&tree, syntax("odin"), file, context.temp_allocator))
}

// an error shows the line, underlines the mistake, and suggests the name that was probably meant
@(test)
test_error_rendering :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	source := "package main\nfib :: proc(n: int) -> int {\n    return fib2(n)\n}"
	file, diagnostics := parse(&tree, syntax("odin"), source)
	check(&tree, file, &diagnostics)
	if !testing.expect_value(t, len(diagnostics), 1) do return
	builder := strings.builder_make(context.temp_allocator)
	render_diagnostic(&builder, "fib.fodin", source, diagnostics[0], false)
	text := strings.to_string(builder)
	testing.expect(t, strings.contains(text, "error[F0003]: `fib2` is not defined"), text)
	testing.expect(t, strings.contains(text, "--> fib.fodin:3:12"), text)
	testing.expect(t, strings.contains(text, "3 |     return fib2(n)"), text)
	testing.expect(t, strings.contains(text, "^^^^ not found in this scope"), text)
	testing.expect(t, strings.contains(text, "= help: a similar name exists: `fib`"), text)
}

@(test)
test_edit_distance :: proc(t: ^testing.T) {
	testing.expect_value(t, edit_distance("itn", "int"), 1)
	testing.expect_value(t, edit_distance("kitten", "sitting"), 3)
}

// the same mistake is worded the way the view being edited spells its types
@(test)
test_errors_use_the_views_spelling :: proc(t: ^testing.T) {
	source := "package main\nmain :: proc() {\n    x: f64 = \"hi\"\n}"
	for test_case in ([][2]string{{"odin", "`f64`"}, {"c", "`double`"}, {"rust", "`f64`"}, {"go", "`float64`"}}) {
		tree: Tree
		tree_init(&tree)
		defer tree_destroy(&tree)
		file, diagnostics := parse(&tree, syntax("odin"), source)
		check(&tree, file, &diagnostics)
		if !testing.expect_value(t, len(diagnostics), 1) do continue
		builder := strings.builder_make(context.temp_allocator)
		render_diagnostic(&builder, "x", source, diagnostics[0], false, syntax(test_case[0]))
		text := strings.to_string(builder)
		testing.expectf(t, strings.contains(text, "mismatched types"), "%s: %s", test_case[0], text)
		testing.expectf(t, strings.contains(text, fmt_expected(test_case[1])), "%s: %s", test_case[0], text)
	}
}

fmt_expected :: proc(type: string) -> string {
	return strings.concatenate({"expected ", type, ", found `"}, context.temp_allocator)
}

// a missing expression is "expected an expression", not a list of every token that could start one
@(test)
test_expected_expression :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	_, diagnostics := parse(&tree, syntax("odin"), "package main\nmain :: proc() {\n    return 1 +\n}")
	if !testing.expect(t, len(diagnostics) > 0) do return
	testing.expect_value(t, diagnostic_message(diagnostics[0]), "expected an expression, found the end of the line")
}

// no view needs the tree form for a kind of node: every one spells all of them
@(test)
test_no_view_falls_back_to_tree_form :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("func"), showcase())
	testing.expect_value(t, len(diagnostics), 0)
	for candidate in syntaxes {
		if candidate.name == "func" || candidate.name == "lisp" do continue // lisp is made of such lists
		view := print_tree(&tree, candidate, file, context.temp_allocator)
		for tree_form in ([]string{"(typed_var", "(struct ", "(case (", "(switch ", "(for_each", "(defer ", "(bit_set "}) {
			testing.expectf(t, !strings.contains(view, tree_form), "%s still prints %s", candidate.name, tree_form)
		}
	}
}

GENERIC_TYPES_PROGRAM :: `package main

Pair :: struct(A: typeid, B: typeid) {
    first: A,
    second: B,
}

Node :: struct(T: typeid) {
    value: T,
    next: ^Node(T),
}

Buffer :: struct(N: int) {
    data: [N]u8,
}

Maybe :: union(T: typeid) {T, bool}

swap :: proc(p: Pair($A, $B)) -> Pair(B, A) {
    return Pair(B, A){p.second, p.first}
}

first_of :: proc(buffer: Buffer($N)) -> u8 {
    return buffer.data[0]
}

main :: proc() {
    p := Pair(i32, f32){1, 2.5}
    q := swap(p)
    x: f32 = q.first
    n: Node(i32)
    n.value = 3
    link := &n
    n.next = link
    b: Buffer(16)
    b.data[2] = 7
    c := first_of(b)
    m: Maybe(i32)
    m = 4
    nested: Pair(i32, Pair(u8, bool))
    nested.second.first = 1
}
`

@(test)
generic_structs_and_unions_are_instantiated :: proc(t: ^testing.T) {
	messages := messages_of(GENERIC_TYPES_PROGRAM)
	for message in messages do testing.expectf(t, false, "%s", message)
}

@(test)
generic_types_report_their_mistakes :: proc(t: ^testing.T) {
	declarations := `package main
Pair :: struct(A: typeid, B: typeid) {
    first: A,
    second: B,
}
Buffer :: struct(N: int) {
    data: [N]u8,
}
Plain :: struct {
    x: i32,
}
`
	Case :: struct {
		body, message: string,
	}
	cases := [?]Case {
		{"x: Pair(i32)", "`Pair` takes 2 arguments, got 1"},
		{"x: Pair", "`Pair` is generic: write its arguments"},
		{"x: Plain(i32)", "`Plain` is not generic"},
		{"x: Pair(i32, Missing)", "unknown type `Missing`"},
		{"x: Buffer(i32)", "`N` of `Buffer` is a constant"},
		{"x: Buffer(0)", "an array length must be a constant integer above zero"},
		{"x: Pair(i32, f32)\n    y: Pair(i32, f64)\n    y = x", "mismatched types"},
		{"x: Pair(i32, f32)\n    y: Pair(i32, f32)\n    y = x", ""},
		{"x := Pair(i32, f32){1, 2}\n    y: i32 = x.third", "`Pair(i32, f32)` has no field `third`"},
	}
	for entry in cases {
		source := strings.concatenate({declarations, "main :: proc() {\n    ", entry.body, "\n}\n"}, context.temp_allocator)
		messages := messages_of(source)
		if entry.message == "" {
			testing.expectf(t, len(messages) == 0, "`%s` should be fine, got %v", entry.body, messages)
			continue
		}
		found := false
		for message in messages do found ||= strings.contains(message, entry.message)
		testing.expectf(t, found, "`%s` should say `%s`, got %v", entry.body, entry.message, messages)
	}
}

@(test)
context_is_a_variable_with_two_fields :: proc(t: ^testing.T) {
	Case :: struct {
		body, message: string,
	}
	cases := [?]Case {
		{"context.allocator = arena_allocator(64)\n    p := new(int, context.allocator)\n    free(p)", ""},
		{"context.user_ptr = nil", ""},
		{"saved := context\n    context = saved", ""},
		{"context.allocator = 5", "mismatched types"},
		{"x := context.missing", "`context` has no field `missing`"},
		{"context := 1", "`context` is reserved"},
		{"x: Context\n    x.allocator = heap_allocator()", ""},
	}
	for entry in cases {
		source := strings.concatenate({"package main\nmain :: proc() {\n    ", entry.body, "\n}\n"}, context.temp_allocator)
		messages := messages_of(source)
		if entry.message == "" {
			testing.expectf(t, len(messages) == 0, "`%s` should be fine, got %v", entry.body, messages)
			continue
		}
		found := false
		for message in messages do found ||= strings.contains(message, entry.message)
		testing.expectf(t, found, "`%s` should say `%s`, got %v", entry.body, entry.message, messages)
	}
}

// what check warns about, as the messages: warnings are not errors, so they are not in `diagnostics`
warnings_of :: proc(source: string, project: ^Project = nil) -> []string {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root, diagnostics := parse(&tree, syntax("odin"), strings.clone(source, tree_allocator(&tree)))
	defer delete(diagnostics)
	if project != nil do root = resolve_packages(&tree, root, project, &diagnostics)
	check(&tree, root, &diagnostics)
	messages := make([]string, len(tree.warnings), context.temp_allocator)
	for warning, index in tree.warnings {
		messages[index] = strings.clone(diagnostic_message(warning), context.temp_allocator)
	}
	return messages
}

@(test)
unused_variables_and_imports_are_warnings :: proc(t: ^testing.T) {
	// used, unused, `_`-prefixed, a parameter, a loop variable: only the unused declared variable is warned about
	warnings := warnings_of(`package main
import "core:fmt"
import "core:os"

helper :: proc(unused_parameter: int) -> int {
    count := 1
    spare := 2
    _kept := 3
    for i in 0 ..< 3 {
    }
    return count
}

main :: proc() {
    fmt.println(helper(1))
}`)
	testing.expect_value(t, len(warnings), 2)
	if len(warnings) == 2 {
		testing.expect_value(t, warnings[0], "`os` is imported but never used") // in the order of the file
		testing.expect_value(t, warnings[1], "`spare` is declared but never used")
	}

	// an error is still an error, and a warning is never one: a program that is fine says nothing
	clean := warnings_of(`package main
main :: proc() {
    x := 1
    x = 2
    y := x + 1
    y += 1
}`)
	testing.expect_value(t, len(clean), 0)

	// a flat import is used by anything of it that is used, an aliased one by its name
	project := Project{}
	flat := warnings_of(`package main
import "vendor:raylib"
import rl "vendor:sdl3"
main :: proc() {
    CloseWindow()
}`, &project)
	testing.expect_value(t, len(flat), 1)
	if len(flat) == 1 do testing.expect_value(t, flat[0], "`rl` is imported but never used")

	// a generic procedure's locals are warned about by no one, instances or not
	generic := warnings_of(`package main
first :: proc(a: $T) -> T {
    spare := a
    return a
}
main :: proc() {
    x := first(1)
    y := first(2.5)
}`)
	testing.expect_value(t, len(generic), 2) // x and y
}

// `#view("table", "caption")` is metadata for an editor: it parses, checks and prints, and changes nothing in the program
@(test)
test_view_metadata :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	source := "package main\n#view(\"table\", \"Points\") LIMIT :: 3\n\nmain :: proc() {\n}"
	file, diagnostics := parse(&tree, syntax("odin"), source)
	check(&tree, file, &diagnostics)
	for diagnostic in diagnostics do testing.expectf(t, false, "unexpected: %s", diagnostic_message(diagnostic))
	bad, bad_diagnostics := parse(&tree, syntax("odin"), "package main\n#view(3) LIMIT :: 3\n\nmain :: proc() {\n}")
	check(&tree, bad, &bad_diagnostics)
	testing.expect(t, len(bad_diagnostics) > 0, "#view takes strings")
}

// a loop over literal bounds is written out, once for each value; another loop is left alone
@(test)
test_unroll_loops :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	source := "package main\n\nmain :: proc() {\n    for i in 0..<3 {\n        print(i)\n    }\n    for j in 0..<n {\n        print(j)\n    }\n}"
	file, diagnostics := parse(&tree, syntax("odin"), source)
	testing.expect(t, len(diagnostics) == 0)
	unrolled := unroll_loops(&tree, file)
	text := print_tree(&tree, syntax("odin"), unrolled, context.temp_allocator)
	testing.expect(t, strings.contains(text, "print(0)") && strings.contains(text, "print(1)") && strings.contains(text, "print(2)"), text)
	testing.expect(t, strings.contains(text, "for j in 0..<n"), text)
	testing.expect(t, !strings.contains(text, "for i in"), text)
}
