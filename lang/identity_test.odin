#+build !js
package lang

import "core:strings"
import "core:testing"

BEFORE :: `package main

alpha :: proc() {
    a := 1
    b := 2
}

beta :: proc() {
    c := 3
}

gamma :: proc() {
    d := 4
}`

parse_odin :: proc(tree: ^Tree, source: string) -> Node_Id {
	root, _ := parse(tree, syntax("odin"), strings.clone(source, tree_allocator(tree)))
	return root
}

// the declarations of the file, by name
declaration :: proc(tree: ^Tree, root: Node_Id, name: string) -> Node_Id {
	for item in list_items(tree, tree.nodes[root].slots[0]) {
		if atom_text(tree, tree.nodes[item].atom) == name do return item
	}
	return 0
}

@(test)
uids_survive_a_reparse :: proc(t: ^testing.T) {
	old, new: Tree
	tree_init(&old)
	tree_init(&new)
	defer tree_destroy(&old)
	defer tree_destroy(&new)

	old_root := parse_odin(&old, BEFORE)
	assign_uids(&old, old_root)
	// every node has one, and they're all different
	seen := map[Node_Uid]bool{}
	defer delete(seen)
	for node in 1 ..< len(old.nodes) do if int(node) < len(old.uids) && old.uids[node] != 0 {
		testing.expect(t, old.uids[node] not_in seen)
		seen[old.uids[node]] = true
	}
	testing.expect(t, old.uids[old_root] != 0)

	// a statement inserted into alpha, beta renamed, gamma unchanged
	edited, _ := strings.replace_all(BEFORE, "    b := 2\n", "    b := 2\n    z := 9\n", context.temp_allocator)
	edited, _ = strings.replace_all(edited, "beta", "beta_two", context.temp_allocator)
	new_root := parse_odin(&new, edited)
	assign_uids(&new, new_root, &old, old_root)

	testing.expect_value(t, uid_of(&new, new_root), uid_of(&old, old_root))
	for name in ([]string{"alpha", "gamma"}) {
		testing.expect_value(t, uid_of(&new, declaration(&new, new_root, name)), uid_of(&old, declaration(&old, old_root, name)))
	}
	// the rename keeps its identity, and so does what's inside it
	renamed, original := declaration(&new, new_root, "beta_two"), declaration(&old, old_root, "beta")
	testing.expect_value(t, uid_of(&new, renamed), uid_of(&old, original))
	testing.expect(t, uid_of(&new, renamed) != 0)
	// the statements already in alpha keep theirs; the one inserted is new
	alpha_old, alpha_new := declaration(&old, old_root, "alpha"), declaration(&new, new_root, "alpha")
	body_old := list_items(&old, old.nodes[Node_Id(old.nodes[alpha_old].slots[1])].slots[0])
	body_new := list_items(&new, new.nodes[Node_Id(new.nodes[alpha_new].slots[1])].slots[0])
	testing.expect_value(t, len(body_new), len(body_old) + 1)
	testing.expect_value(t, uid_of(&new, body_new[0]), uid_of(&old, body_old[0]))
	testing.expect_value(t, uid_of(&new, body_new[1]), uid_of(&old, body_old[1]))
	testing.expect(t, uid_of(&new, body_new[2]) > old.next_uid)
	// and a uid finds its node again
	testing.expect_value(t, find_uid(&new, uid_of(&old, original)), renamed)
}

@(test)
uids_follow_a_deleted_declaration :: proc(t: ^testing.T) {
	old, new: Tree
	tree_init(&old)
	tree_init(&new)
	defer tree_destroy(&old)
	defer tree_destroy(&new)
	old_root := parse_odin(&old, BEFORE)
	assign_uids(&old, old_root)
	edited, _ := strings.replace_all(BEFORE, "beta :: proc() {\n    c := 3\n}\n\n", "", context.temp_allocator)
	new_root := parse_odin(&new, edited)
	assign_uids(&new, new_root, &old, old_root)
	for name in ([]string{"alpha", "gamma"}) {
		testing.expect_value(t, uid_of(&new, declaration(&new, new_root, name)), uid_of(&old, declaration(&old, old_root, name)))
	}
	testing.expect_value(t, declaration(&new, new_root, "beta"), 0)
}

@(test)
runs_map_text_and_nodes :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root := parse_odin(&tree, BEFORE)
	render := render_tree(&tree, syntax("odin"), root)
	defer render_destroy(render)

	// the render is what print_tree prints
	testing.expect_value(t, render.text, print_tree(&tree, syntax("odin"), root, context.temp_allocator))
	start, end, ok := node_range(render, root)
	testing.expect(t, ok && start == 0 && int(end) == len(render.text))

	// every offset in a name finds an identifier-ish node whose range contains it, and the range is inside its parent's
	offset := u32(strings.index(render.text, "beta"))
	for delta in u32(0) ..< 4 {
		found := node_at(render, offset + delta)
		testing.expect_value(t, tree.nodes[found].kind, Node_Kind.FunctionDeclaration)
		_, _, in_range := node_range(render, found)
		testing.expect(t, in_range)
	}
	// inside a body: the innermost node is deeper than the declaration
	inner := node_at(render, u32(strings.index(render.text, "c := 3")) + 5)
	testing.expect(t, tree.nodes[inner].kind == .IntegerLiteral)
	for run in render.runs do if run.parent != NO_RUN {
		parent := render.runs[run.parent]
		testing.expect(t, parent.start <= run.start && run.end <= parent.end)
	}
	line, column := offset_position(render, u32(strings.index(render.text, "gamma")))
	testing.expect_value(t, column, 0)
	testing.expect(t, line > 5)
}
