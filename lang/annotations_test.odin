#+build !js
package lang

import "core:testing"

ANNOTATED_SOURCE :: "package main\n\nfirst :: proc() {\n}\n\nsecond :: proc() {\n}\n"

parse_with_uids :: proc(tree: ^Tree, source: string, previous: ^Tree = nil, previous_root: Node_Id = 0) -> Node_Id {
	root, _ := parse(tree, syntax("odin"), source)
	assign_uids(tree, root, previous, previous_root)
	return root
}

declaration_named :: proc(tree: ^Tree, root: Node_Id, name: string) -> Node_Id {
	for declaration in list_items(tree, tree.nodes[root].slots[0]) {
		if atom_text(tree, tree.nodes[declaration].atom) == name do return declaration
	}
	return 0
}

@(test)
test_annotation_keys_keep_their_kind :: proc(t: ^testing.T) {
	id, ok := register_annotation_key("test_key_kind", .Integer)
	testing.expect(t, ok)
	again, same := register_annotation_key("test_key_kind", .Integer)
	testing.expect(t, same && again == id)
	_, other := register_annotation_key("test_key_kind", .Text)
	testing.expect(t, !other)
}

@(test)
test_annotations_are_set_read_and_removed :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root := parse_with_uids(&tree, ANNOTATED_SOURCE)
	first, second := declaration_named(&tree, root, "first"), declaration_named(&tree, root, "second")
	priority, _ := register_annotation_key("test_priority", .Integer)
	owner, _ := register_annotation_key("test_owner", .Text)

	_, found := annotation(&tree, first, priority)
	testing.expect(t, !found)
	testing.expect(t, annotate(&tree, second, priority, 7))
	testing.expect(t, annotate(&tree, first, priority, 3))
	testing.expect(t, annotate(&tree, second, priority, 9)) // replaces
	value, _ := annotation(&tree, second, priority)
	testing.expect_value(t, value, 9)
	testing.expect_value(t, annotation_count(&tree, priority), 2)

	testing.expect(t, annotate_text(&tree, first, owner, "ana"))
	text, has_text := annotation_text(&tree, first, owner)
	testing.expect(t, has_text && text == "ana")

	testing.expect(t, remove_annotation(&tree, first, priority))
	testing.expect(t, !remove_annotation(&tree, first, priority))
	testing.expect_value(t, annotation_count(&tree, priority), 1)
	testing.expect(t, !annotate(&tree, Node_Id(len(tree.nodes) + 5), priority, 1)) // no uid
}

@(test)
test_a_table_is_sorted_by_uid :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root := parse_with_uids(&tree, ANNOTATED_SOURCE)
	key, _ := register_annotation_key("test_sorted", .Flag)
	for index := len(tree.nodes) - 1; index >= 1; index -= 1 do annotate(&tree, Node_Id(index), key)
	table := tree.annotations[key]
	testing.expect_value(t, len(table.uids), len(tree.nodes) - 1)
	for index in 1 ..< len(table.uids) do testing.expect(t, table.uids[index - 1] < table.uids[index])
	_ = root
}

@(test)
test_a_cursor_steps_through_a_walk_in_any_order :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root := parse_with_uids(&tree, ANNOTATED_SOURCE)
	key, _ := register_annotation_key("test_cursor", .Integer)
	for index in 1 ..< len(tree.nodes) do if index % 3 == 0 do annotate(&tree, Node_Id(index), key, i64(index))

	forward := annotation_cursor(&tree, key)
	for index in 1 ..< len(tree.nodes) {
		value, found := cursor_value(&forward, uid_of(&tree, Node_Id(index)))
		testing.expect_value(t, found, index % 3 == 0)
		if found do testing.expect_value(t, value, i64(index))
	}
	backward := annotation_cursor(&tree, key)
	for index := len(tree.nodes) - 1; index >= 1; index -= 1 {
		_, found := cursor_value(&backward, uid_of(&tree, Node_Id(index)))
		testing.expect_value(t, found, index % 3 == 0)
	}
	_ = root
}

@(test)
test_annotations_survive_a_reparse :: proc(t: ^testing.T) {
	old, next: Tree
	tree_init(&old)
	tree_init(&next)
	defer tree_destroy(&old)
	defer tree_destroy(&next)
	old_root := parse_with_uids(&old, ANNOTATED_SOURCE)
	owner, _ := register_annotation_key("test_survivor", .Text)
	annotate_text(&old, declaration_named(&old, old_root, "first"), owner, "ana")
	annotate_text(&old, declaration_named(&old, old_root, "second"), owner, "bo")

	// a declaration is added in front: both keep what they carry, the new one carries nothing
	edited := "package main\n\nbefore :: proc() {\n}\n\nfirst :: proc() {\n}\n\nsecond :: proc() {\n}\n"
	root := parse_with_uids(&next, edited, &old, old_root)
	carry_annotations(&next, &old)
	text, found := annotation_text(&next, declaration_named(&next, root, "first"), owner)
	testing.expect(t, found && text == "ana")
	text, found = annotation_text(&next, declaration_named(&next, root, "second"), owner)
	testing.expect(t, found && text == "bo")
	_, added := annotation(&next, declaration_named(&next, root, "before"), owner)
	testing.expect(t, !added)

	// `second` is deleted: its annotation goes with it
	last: Tree
	tree_init(&last)
	defer tree_destroy(&last)
	root = parse_with_uids(&last, "package main\n\nfirst :: proc() {\n}\n", &old, old_root)
	carry_annotations(&last, &old)
	testing.expect_value(t, annotation_count(&last, owner), 1)
	text, found = annotation_text(&last, declaration_named(&last, root, "first"), owner)
	testing.expect(t, found && text == "ana")
}

@(test)
test_a_directive_named_like_a_key_is_kept_as_data :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	owner, _ := register_annotation_key("test_directive_owner", .Text)
	hot, _ := register_annotation_key("test_directive_hot", .Flag)
	source := "package main\n\n#test_directive_owner(\"ana\") #test_directive_hot first :: proc() {\n}\n\nsecond :: proc() {\n}\n"
	root, _ := parse(&tree, syntax("odin"), source)
	diagnostics: [dynamic]Diagnostic
	defer delete(diagnostics)
	check(&tree, root, &diagnostics)
	testing.expect_value(t, len(diagnostics), 0)

	collect_directive_annotations(&tree, root)
	first := unwrap(&tree, list_items(&tree, tree.nodes[root].slots[0])[0])
	text, found := annotation_text(&tree, first, owner)
	testing.expect(t, found && text == "ana")
	_, flagged := annotation(&tree, first, hot)
	testing.expect(t, flagged)
	testing.expect_value(t, annotation_count(&tree, owner), 1)
}

@(test)
test_a_directive_that_does_not_fit_its_key_is_reported :: proc(t: ^testing.T) {
	register_annotation_key("test_directive_strict", .Integer)
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	for source in ([]string{"package main\n\n#test_directive_strict(\"x\") f :: proc() {\n}\n", "package main\n\n#test_directive_strict f :: proc() {\n}\n"}) {
		tree_reset(&tree)
		root, _ := parse(&tree, syntax("odin"), source)
		diagnostics: [dynamic]Diagnostic
		defer delete(diagnostics)
		check(&tree, root, &diagnostics)
		testing.expect_value(t, len(diagnostics), 1)
	}
	tree_reset(&tree)
	root, _ := parse(&tree, syntax("odin"), "package main\n\n#test_directive_nobody f :: proc() {\n}\n")
	diagnostics: [dynamic]Diagnostic
	defer delete(diagnostics)
	check(&tree, root, &diagnostics)
	testing.expect_value(t, len(diagnostics), 1)
	testing.expect_value(t, diagnostics[0].code, Diagnostic_Code.Unknown_Directive)
}
