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
	root, parse_errors := parse(&tree, syntax("odin"), strings.clone(source, tree_allocator(&tree)))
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
