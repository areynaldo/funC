// Stable identity: a node keeps its `Node_Uid` when its text is parsed again, so anything that
// refers to a node (an annotation, a selection, a diagnostic, a rename) survives an edit.
//
// uids are a column of their own beside the nodes (`tree.uids`, 0 = none). Parsing never touches
// it; `assign_uids` fills it, after the parse, from the tree this one replaces:
//
//     parse(&new_tree, ...)
//     assign_uids(&new_tree, root, &old_tree, old_root)    // old_tree can be nil: all uids are fresh
//
// Matching is by structure, never by text offsets: two nodes match when they have the same kind at
// the same place in matching parents. Lists are lined up as sequences, so inserting or removing a
// declaration or statement leaves its neighbours alone.
package lang

Node_Uid :: distinct u32

// the uid of a node, or 0 if it has none (a node added by the checker, or before assign_uids)
uid_of :: proc(tree: ^Tree, node: Node_Id) -> Node_Uid {
	return int(node) < len(tree.uids) ? tree.uids[node] : 0
}

find_uid :: proc(tree: ^Tree, uid: Node_Uid) -> Node_Id {
	for found, node in tree.uids do if found == uid && uid != 0 do return Node_Id(node)
	return 0
}

// Give every node under `root` a uid: the one of the node it matches in `previous`, or else a new one.
// New uids continue after the previous tree's, so they are never reused.
assign_uids :: proc(tree: ^Tree, root: Node_Id, previous: ^Tree = nil, previous_root: Node_Id = 0) {
	resize(&tree.uids, len(tree.nodes))
	for &uid in tree.uids do uid = 0
	if previous != nil {
		tree.next_uid = max(tree.next_uid, previous.next_uid)
		if previous_root != 0 && root != 0 && previous.nodes[previous_root].kind == tree.nodes[root].kind {
			match_nodes(previous, previous_root, tree, root)
		}
	}
	// every node of the file, matched or not: a fresh uid for each that is still without one
	number :: proc(tree: ^Tree, node: Node_Id) {
		if node == 0 do return
		if tree.uids[node] == 0 {
			tree.next_uid += 1
			tree.uids[node] = tree.next_uid
		}
		for field in FIELDS[tree.nodes[node].kind] {
			switch field.kind {
			case .Atom:
			case .Child: number(tree, Node_Id(tree.nodes[node].slots[field.slot]))
			case .List:  for item in list_items(tree, tree.nodes[node].slots[field.slot]) do number(tree, item)
			}
		}
	}
	number(tree, root)
}

// `old` and `new` are the same kind: they are the same node, and so are the children that line up
@(private = "file")
match_nodes :: proc(old_tree: ^Tree, old: Node_Id, new_tree: ^Tree, new: Node_Id) {
	new_tree.uids[new] = old_tree.uids[old]
	old_node, new_node := old_tree.nodes[old], new_tree.nodes[new]
	for field in FIELDS[new_node.kind] {
		switch field.kind {
		case .Atom:
		case .Child:
			child_old, child_new := Node_Id(old_node.slots[field.slot]), Node_Id(new_node.slots[field.slot])
			if child_old != 0 && child_new != 0 && old_tree.nodes[child_old].kind == new_tree.nodes[child_new].kind {
				match_nodes(old_tree, child_old, new_tree, child_new)
			}
		case .List:
			match_lists(old_tree, list_items(old_tree, old_node.slots[field.slot]), new_tree, list_items(new_tree, new_node.slots[field.slot]))
		}
	}
}

// Whether two list items are plausibly the same one: the same kind and the same name.
// (Statements have no name, so they're told apart by kind and by position.)
@(private = "file")
same_item :: proc(old_tree: ^Tree, old: Node_Id, new_tree: ^Tree, new: Node_Id) -> bool {
	old_node, new_node := old_tree.nodes[old], new_tree.nodes[new]
	return old_node.kind == new_node.kind && atom_text(old_tree, old_node.atom) == atom_text(new_tree, new_node.atom)
}

// Line up two lists: equal items at the start and at the end first (an edit is usually one place),
// then what's between, longest common subsequence when the two sides differ in length. Items that
// are left over in a gap of the same size on both sides are the same items, changed (a rename).
@(private = "file")
match_lists :: proc(old_tree: ^Tree, old: []Node_Id, new_tree: ^Tree, new: []Node_Id) {
	old, new := old, new
	for len(old) > 0 && len(new) > 0 && same_item(old_tree, old[0], new_tree, new[0]) {
		match_nodes(old_tree, old[0], new_tree, new[0])
		old, new = old[1:], new[1:]
	}
	for len(old) > 0 && len(new) > 0 && same_item(old_tree, old[len(old) - 1], new_tree, new[len(new) - 1]) {
		match_nodes(old_tree, old[len(old) - 1], new_tree, new[len(new) - 1])
		old, new = old[:len(old) - 1], new[:len(new) - 1]
	}
	if len(old) == 0 || len(new) == 0 do return

	if len(old) != len(new) && len(old) * len(new) <= 1 << 20 {
		// lengths[i][j]: the common subsequence of old[i:] and new[j:]
		scratch := scratch_begin()
		defer scratch_end(scratch)
		width := len(new) + 1
		lengths := make([]u32, (len(old) + 1) * width, scratch.allocator)
		for i := len(old) - 1; i >= 0; i -= 1 {
			for j := len(new) - 1; j >= 0; j -= 1 {
				if same_item(old_tree, old[i], new_tree, new[j]) {
					lengths[i * width + j] = lengths[(i + 1) * width + j + 1] + 1
				} else {
					lengths[i * width + j] = max(lengths[(i + 1) * width + j], lengths[i * width + j + 1])
				}
			}
		}
		// walk the table, matching anchors and handing each gap between them to the same-size rule
		i, j, gap_i, gap_j := 0, 0, 0, 0
		for i < len(old) && j < len(new) {
			if same_item(old_tree, old[i], new_tree, new[j]) {
				match_gap(old_tree, old[gap_i:i], new_tree, new[gap_j:j])
				match_nodes(old_tree, old[i], new_tree, new[j])
				i, j = i + 1, j + 1
				gap_i, gap_j = i, j
			} else if lengths[(i + 1) * width + j] >= lengths[i * width + j + 1] {
				i += 1
			} else {
				j += 1
			}
		}
		match_gap(old_tree, old[gap_i:], new_tree, new[gap_j:])
		return
	}
	match_gap(old_tree, old, new_tree, new)
}

// items between two anchors: the same number on both sides means each was changed in place
@(private = "file")
match_gap :: proc(old_tree: ^Tree, old: []Node_Id, new_tree: ^Tree, new: []Node_Id) {
	if len(old) != len(new) do return
	for index in 0 ..< len(old) {
		if old_tree.nodes[old[index]].kind == new_tree.nodes[new[index]].kind do match_nodes(old_tree, old[index], new_tree, new[index])
	}
}
