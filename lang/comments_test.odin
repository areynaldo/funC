#+build !js
package lang

import "core:strings"
import "core:testing"

COMMENTED_ODIN :: `// A small program.
//
// It says hello.
package main
import "core:fmt"

// ---- greetings ----

// Point is a place on the screen.
// It has two coordinates.
Point :: struct {
    // the column
    x: int, // from the left
    y: int,
}

// hello says hello.
hello :: proc() {
    // say it
    fmt.println("Hellope!") // loudly
    // and again

    fmt.println("again")
}

// main runs the program.
main :: proc() {
    hello()
}`

@(test)
test_comments_are_in_the_tree :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, diagnostics := parse(&tree, syntax("odin"), COMMENTED_ODIN)
	testing.expect_value(t, len(diagnostics), 0)

	header := tree.comments[tree.nodes[file].comment]
	testing.expect_value(t, atom_text(&tree, header.note), "A small program.\n\nIt says hello.")
	testing.expect(t, !header.gap)

	items := list_items(&tree, tree.nodes[file].slots[0])
	section := tree.comments[tree.nodes[items[1]].comment]
	testing.expect_value(t, atom_text(&tree, section.note), "---- greetings ----")
	testing.expect_value(t, atom_text(&tree, section.doc), "Point is a place on the screen.\nIt has two coordinates.")

	fields := list_items(&tree, tree.nodes[items[1]].slots[0])
	first := tree.comments[tree.nodes[fields[0]].comment]
	testing.expect_value(t, atom_text(&tree, first.doc), "the column")
	testing.expect_value(t, atom_text(&tree, first.trailing), "from the left")
	testing.expect_value(t, tree.nodes[fields[1]].comment, 0)

	// a comment above a statement is prose, not documentation
	body := list_items(&tree, tree.nodes[tree.nodes[items[2]].slots[1]].slots[0])
	say := tree.comments[tree.nodes[body[0]].comment]
	testing.expect_value(t, atom_text(&tree, say.note), "say it")
	testing.expect_value(t, say.doc, 0)
	testing.expect_value(t, atom_text(&tree, say.trailing), "loudly")
	again := tree.comments[tree.nodes[body[1]].comment]
	testing.expect_value(t, atom_text(&tree, again.note), "and again")
	testing.expect(t, again.gap)
}

// the same source in the Odin view, the tree form, and the Odin view again
@(test)
test_comments_round_trip :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, _ := parse(&tree, syntax("odin"), COMMENTED_ODIN)
	testing.expect_value(t, print_tree(&tree, syntax("odin"), file, context.temp_allocator), COMMENTED_ODIN)

	tree_form := print_tree(&tree, syntax("func"), file, context.temp_allocator)
	func_file, func_diagnostics := parse(&tree, syntax("func"), tree_form)
	testing.expect_value(t, len(func_diagnostics), 0)
	testing.expect_value(t, print_tree(&tree, syntax("func"), func_file, context.temp_allocator), tree_form)
	testing.expect_value(t, print_tree(&tree, syntax("odin"), func_file, context.temp_allocator), COMMENTED_ODIN)
}

COMMENTED_FUNC :: `; Says hello.
(file "main"
    (import "core:fmt")

    ; hello says hello.
    (proc "hello"
        (block
            ; say it
            (expr (call (select (id "fmt") "println") (str "Hellope!"))) ; loudly
            ; and again

            (return)))

    ; a section

    ; Point is a place.
    (struct "Point"
        ; the column
        (param "x" (type "int")) ; from the left
        (param "y" (type "int")) ; last one
        ))`

// every syntax prints the comments and reads them back
@(test)
test_comments_in_every_syntax :: proc(t: ^testing.T) {
	for candidate in syntaxes {
		tree: Tree
		tree_init(&tree)
		defer tree_destroy(&tree)
		file, diagnostics := parse(&tree, syntax("func"), COMMENTED_FUNC)
		testing.expect_value(t, len(diagnostics), 0)
		expected := print_tree(&tree, syntax("func"), file, context.temp_allocator)
		view := print_tree(&tree, candidate, file, context.temp_allocator)
		view_file, view_diagnostics := parse(&tree, candidate, view)
		testing.expectf(t, len(view_diagnostics) == 0, "%s: %s\n%s", candidate.name, len(view_diagnostics) > 0 ? diagnostic_message(view_diagnostics[0]) : "", view)
		again := print_tree(&tree, syntax("func"), view_file, context.temp_allocator)
		// a view that writes fields on one line has nowhere to put what is said about them
		if candidate.name == "lua" do continue
		testing.expectf(t, again == expected, "%s view lost comments:\n%s\n---\n%s\n---\n%s", candidate.name, view, expected, again)
	}
}

// a syntax can spell one directive its own way, and read it back
@(test)
test_directive_spelling :: proc(t: ^testing.T) {
	text := "name = decorated\nextension = .fdec\nlayout = indent\ndirective.macro = '@macro' [newline target]\n"
	custom, load_diagnostics := new_syntax(text, context.temp_allocator)
	// the tree form is where the other kinds come from, and `directive` is one of them
	testing.expect_value(t, len(load_diagnostics), 0)
	if len(load_diagnostics) > 0 do return
	defer syntax_destroy(custom)

	source := "(file \"main\" (directive \"macro\" (proc \"twice\" (params (param \"x\" (type \"expr\"))) (type \"expr\") (block (return (id \"x\"))))) (directive \"assert\" (gt (id \"x\") (int 0))))"
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	file, _ := parse(&tree, syntax("func"), source)
	view := print_tree(&tree, custom, file, context.temp_allocator)
	testing.expectf(t, strings.contains(view, "@macro\n"), "no decorator in:\n%s", view)
	view_file, view_diagnostics := parse(&tree, custom, view)
	testing.expect_value(t, len(view_diagnostics), 0)
	testing.expect_value(t, print_tree(&tree, syntax("func"), view_file, context.temp_allocator), print_tree(&tree, syntax("func"), file, context.temp_allocator))
}

@(test)
test_directive_spelling_mistakes :: proc(t: ^testing.T) {
	cases := [][2]string {
		{"directive.nothing = '@x' target\n", "no directive `nothing`"},
		{"directive.macro = '@macro' name [target]\n", "writes its name itself"},
		{"directive.macro = '@macro'\n", "doesn't use `target`"},
		{"directive.link = '@link ' target\n", "doesn't use `arguments`"},
		{"directive.macro = name\n", "starts with the text"},
		{"directive.macro = '@a' [target]\ndirective.macro = '@b' [target]\n", "second rule"},
	}
	for test_case in cases {
		_, diagnostics := new_syntax(test_case[0], context.temp_allocator)
		found := false
		for diagnostic in diagnostics do if strings.contains(diagnostic_message(diagnostic, context.temp_allocator), test_case[1]) do found = true
		testing.expectf(t, found, "`%s` should say `%s`", test_case[0], test_case[1])
	}
}
