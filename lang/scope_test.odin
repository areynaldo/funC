#+build !js
package lang

import "core:testing"

SCOPES :: `package main

limit :: 10

scaled :: proc(a: $T) -> T {
    return a * limit
}

leaky :: proc(a: $T) -> T {
    return value
}

main :: proc() {
    value := 1
    if true {
        value := 2.5
        inner: f64 = value
    }
    outer: int = value
    again := 1
    again := 2
    sees_file := proc() -> int {
        return limit
    }
    sees_local := proc() -> int {
        return value
    }
    scaled(value)
    leaky(value)
}`

// A name is found from the innermost scope out; leaving a scope brings back what it hid. A procedure literal or a
// generic instance sees the file's names and not the locals of the procedure around it
@(test)
test_scopes_shadow_and_unwind :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("odin"), SCOPES)
	testing.expect_value(t, len(diagnostics), 0)
	check(&tree, file, &diagnostics)
	messages := make([dynamic]string, context.temp_allocator)
	for diagnostic in diagnostics do append(&messages, diagnostic_message(diagnostic))
	testing.expectf(t, len(messages) == 3, "got %v", messages[:])
	if len(messages) != 3 do return
	testing.expect_value(t, messages[0], "`again` is already defined here")
	testing.expect_value(t, messages[1], "`value` is not defined") // in the literal `sees_local`
	testing.expect_value(t, messages[2], "`value` is not defined") // in `leaky`, whose copy is made when it is called
}
