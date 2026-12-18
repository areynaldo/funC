#+build !js
package lang

import "core:strings"
import "core:testing"

// parse (in the Odin view), expand and check; the printed result and the diagnostics' messages
expanded :: proc(t: ^testing.T, source: string) -> (text: string, messages: []string) {
	tree: Tree
	tree_init(&tree)
	// the tree has to outlive this procedure for the strings: leak it on purpose into temp memory
	// by printing and copying before it goes
	defer tree_destroy(&tree)
	// a backtick can't be written in a raw string: `~` stands for it in these sources
	replaced, _ := strings.replace_all(source, "~", "`", context.temp_allocator)
	root, parse_errors := parse(&tree, syntax("odin"), strings.clone(replaced, tree_allocator(&tree)))
	testing.expect_value(t, len(parse_errors), 0)
	diagnostics: [dynamic]Diagnostic
	defer delete(diagnostics)
	program := expand_macros(&tree, root, &diagnostics)
	// the checker's complaints about what couldn't be expanded are only noise
	if len(diagnostics) == 0 do check(&tree, program, &diagnostics)
	text = strings.clone(print_tree(&tree, syntax("odin"), program, context.temp_allocator), context.temp_allocator)
	messages = make([]string, len(diagnostics), context.temp_allocator)
	for diagnostic, index in diagnostics do messages[index] = strings.clone(diagnostic_message(diagnostic), context.temp_allocator)
	return
}

@(test)
expression_macro_puts_the_argument_in :: proc(t: ^testing.T) {
	text, messages := expanded(t, `package main

#macro twice :: proc(x: int) -> int {
    return x + x
}

main :: proc() {
    a := twice(2 + 3) * 2
}`)
	testing.expect_value(t, len(messages), 0)
	// the argument is a piece of the tree, so precedence is kept: (2 + 3) + (2 + 3), not 2 + 3 + 2 + 3 * 2
	testing.expect(t, strings.contains(text, "a := (2 + 3 + (2 + 3)) * 2"))
	testing.expect(t, !strings.contains(text, "twice"))
}

@(test)
statement_macro_names_are_fresh :: proc(t: ^testing.T) {
	text, messages := expanded(t, `package main

#macro swap :: proc(a: int, b: int) {
    t := a
    a = b
    b = t
}

main :: proc() {
    t := 1
    u := 2
    swap(t, u)
    swap(u, t)
}`)
	testing.expect_value(t, len(messages), 0)
	// the macro's `t` never meets the caller's, and each expansion has its own
	testing.expect(t, strings.contains(text, "t__1 := t"))
	testing.expect(t, strings.contains(text, "u = t__1"))
	testing.expect(t, strings.contains(text, "t__2 := u"))
	testing.expect(t, strings.contains(text, "t = t__2"))
}

@(test)
macros_use_macros :: proc(t: ^testing.T) {
	text, messages := expanded(t, `package main

#macro twice :: proc(x: int) -> int {
    return x + x
}

#macro quad :: proc(x: int) -> int {
    return twice(twice(x))
}

main :: proc() {
    a := quad(1)
}`)
	testing.expect_value(t, len(messages), 0)
	testing.expect(t, strings.contains(text, "a := 1 + 1 + (1 + 1)"))
}

@(test)
macro_mistakes_are_reported_at_the_call :: proc(t: ^testing.T) {
	_, messages := expanded(t, `package main

#macro twice :: proc(x: int) -> int {
    return x + x
}

#macro show :: proc(x: int) {
    y := x
}

#macro forever :: proc(x: int) -> int {
    return forever(x)
}

main :: proc() {
    a := twice(1, 2)
    b := show(1)
    c := forever(1)
}`)
	testing.expect_value(t, len(messages), 3)
	if len(messages) == 3 {
		testing.expect(t, strings.contains(messages[0], "takes 1 argument, found 2"))
		testing.expect(t, strings.contains(messages[1], "doesn't give a value"))
		testing.expect(t, strings.contains(messages[2], "without end"))
	}
}

@(test)
file_without_macros_is_not_copied :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root, _ := parse(&tree, syntax("odin"), strings.clone(ODIN_SOURCE, tree_allocator(&tree)))
	diagnostics: [dynamic]Diagnostic
	defer delete(diagnostics)
	testing.expect_value(t, expand_macros(&tree, root, &diagnostics), root)
}

@(test)
macro_sees_the_scope_it_is_defined_in :: proc(t: ^testing.T) {
	_, messages := expanded(t, `package main

limit :: 10

#macro too_big :: proc(x: expr) -> expr {
    return x > limit
}

#macro wrong :: proc(x: expr) -> expr {
    return x > bound
}

main :: proc() {
    bound := 3
    a := too_big(bound)
}`)
	// `limit` is the file's own; `bound` is the caller's, and a macro has to say so
	testing.expect_value(t, len(messages), 1)
	if len(messages) == 1 do testing.expect(t, strings.contains(messages[0], "`wrong` uses `bound`") && strings.contains(messages[0], "write `bound"), messages[0])
}

@(test)
backtick_names_the_callers_variable :: proc(t: ^testing.T) {
	text, messages := expanded(t, `package main

#macro bump :: proc(by: expr) {
    ~counter = ~counter + by
}

#macro show_with :: proc(label: expr) {
    counter := 99
    ~total = ~total + counter + label
}

main :: proc() {
    counter := 1
    total := 0
    bump(5)
    show_with(2)
}`)
	testing.expect_value(t, len(messages), 0)
	testing.expect(t, strings.contains(text, "counter = counter + 5"), text)
	// the macro's own `counter` is renamed, so it doesn't meet the caller's
	testing.expect(t, strings.contains(text, "counter__2 := 99"), text)
	testing.expect(t, strings.contains(text, "total = total + counter__2 + 2"), text)
}

@(test)
a_variable_of_the_caller_cannot_hide_what_a_macro_uses :: proc(t: ^testing.T) {
	_, messages := expanded(t, `package main

twice :: proc(x: int) -> int {
    return x * 2
}

#macro twice_double :: proc(x: expr) -> expr {
    return twice(twice(x))
}

main :: proc() {
    a := twice_double(1)
    twice := 5
    b := twice_double(2)
}`)
	testing.expect_value(t, len(messages), 1)
	if len(messages) == 1 do testing.expect(t, strings.contains(messages[0], "would hide it"), messages[0])
}

@(test)
backtick_outside_a_macro_is_an_error :: proc(t: ^testing.T) {
	_, messages := expanded(t, `package main

main :: proc() {
    a := 1
    b := ~a
}`)
	testing.expect_value(t, len(messages), 1)
	if len(messages) == 1 do testing.expect(t, strings.contains(messages[0], "only a #macro has"), messages[0])
}

@(test)
test_alternate_spellings :: proc(t: ^testing.T) {
	source := "package main\nimport \"core:fmt\"\nmain :: proc() {\n\ta := add(twice(add(1, 2)), 3)\n\tfmt.println(a)\n}\n"
	func := find_syntax("func")
	original: Tree
	tree_init(&original)
	defer tree_destroy(&original)
	root, diagnostics := parse(&original, find_syntax("odin"), source)
	testing.expect_value(t, len(diagnostics), 0)
	for pair in ([][2]string{{"pipe", "add(1, 2) |> twice() |> add(3)"}, {"method", "add(1, 2).twice().add(3)"}}) {
		name, expected := pair[0], pair[1]
		syntax := find_syntax(name)
		testing.expect(t, syntax != nil)
		if syntax == nil do continue
		view := print_tree(&original, syntax, root)
		defer delete(view)
		testing.expectf(t, strings.contains(view, expected), "%s view: %s", name, view)
		again: Tree
		tree_init(&again)
		defer tree_destroy(&again)
		root_again, again_diagnostics := parse(&again, syntax, view)
		testing.expect_value(t, len(again_diagnostics), 0)
		// the same program, whichever way its calls are written
		from_view, from_original := print_tree(&again, func, root_again), print_tree(&original, func, root)
		defer delete(from_view)
		defer delete(from_original)
		testing.expect_value(t, from_view, from_original)
	}
	// only a kind that continues an expression can have another spelling
	_, loader_diagnostics := new_syntax("name = bad\nextension = .fbad\nextends = odin\nif.other = first ' ? ' rest\n", context.temp_allocator)
	testing.expect(t, len(loader_diagnostics) > 0)
}

// how the writer spelled a call is kept in the tree: the pipe view shows `a |> twice()` as it was typed, though it
// would write `twice(a)` for a call of its own, and a view with no pipe shows the usual call
@(test)
test_spelling_is_a_mark :: proc(t: ^testing.T) {
	source := "package main\nmain :: proc() {\n\tb := a |> twice()\n\tc := twice(a)\n}\n"
	pipe := find_syntax("pipe")
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root, diagnostics := parse(&tree, pipe, source)
	testing.expect_value(t, len(diagnostics), 0)
	view := print_tree(&tree, pipe, root)
	defer delete(view)
	testing.expect(t, strings.contains(view, "b := a |> twice()"), view)
	testing.expect(t, strings.contains(view, "c := twice(a)"), view)
	other := print_tree(&tree, find_syntax("odin"), root)
	defer delete(other)
	testing.expect(t, strings.contains(other, "b := twice(a)"), other)
	// the mark isn't a different tree
	plain: Tree
	tree_init(&plain)
	defer tree_destroy(&plain)
	plain_root, _ := parse(&plain, find_syntax("odin"), other)
	// the same program: the canonical text of one differs only by the mark
	marked, _ := strings.replace_all(print_tree(&tree, find_syntax("func"), root, context.temp_allocator), "~pipe", "", context.temp_allocator)
	testing.expect_value(t, print_tree(&plain, find_syntax("func"), plain_root, context.temp_allocator), marked)
}

// the canonical text keeps which spelling a node was written in: `(call ...)~pipe`
@(test)
test_spelling_mark_in_canonical_text :: proc(t: ^testing.T) {
	func := find_syntax("func")
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root, diagnostics := parse(&tree, find_syntax("pipe"), "package main\nmain :: proc() {\n\tb := a |> twice()\n\tc := twice(a)\n}\n")
	testing.expect_value(t, len(diagnostics), 0)
	canonical := print_tree(&tree, func, root, context.temp_allocator)
	testing.expect(t, strings.contains(canonical, `(call (id "twice") (id "a"))~pipe`), canonical)
	testing.expect_value(t, strings.count(canonical, "~pipe"), 1)
	// read back, the mark is still there, so the pipe view writes it the way it was typed
	again: Tree
	tree_init(&again)
	defer tree_destroy(&again)
	root_again, again_diagnostics := parse(&again, func, canonical)
	testing.expect_value(t, len(again_diagnostics), 0)
	testing.expect_value(t, print_tree(&again, func, root_again, context.temp_allocator), canonical)
	view := print_tree(&again, find_syntax("pipe"), root_again, context.temp_allocator)
	testing.expect(t, strings.contains(view, "b := a |> twice()"), view)
	testing.expect(t, strings.contains(view, "c := twice(a)"), view)
}
