// Transformations that show a program another way without changing what it does. The editor offers them as displays of the
// same tree: macros expanded (macros.odin) and loops unrolled (here). Nothing is checked or compiled from the result.
package lang

import "core:fmt"
import "core:strconv"

// the longest loop that is written out
UNROLL_LIMIT :: 16

// A copy of the tree where each `for i in 0..<3` with integer literal bounds is its body written out once for each value of `i`.
// Parts that hold no such loop are shared with the original.
unroll_loops :: proc(tree: ^Tree, root: Node_Id) -> Node_Id {
	if root == 0 do return 0
	original := tree.nodes[root]
	copy := original
	changed := false
	for field in FIELDS[original.kind] {
		switch field.kind {
		case .Atom:
		case .Child:
			child := Node_Id(original.slots[field.slot])
			if rewritten := unroll_loops(tree, child); rewritten != child {
				copy.slots[field.slot] = u32(rewritten)
				changed = true
			}
		case .List:
			items := list_items(tree, original.slots[field.slot])
			rewritten := make([dynamic]Node_Id, 0, len(items), context.temp_allocator)
			list_changed := false
			for item in items {
				if statements, is_loop := loop_iterations(tree, item); is_loop {
					for statement in statements do append(&rewritten, unroll_loops(tree, statement))
					list_changed = true
					continue
				}
				result := unroll_loops(tree, item)
				if result != item do list_changed = true
				append(&rewritten, result)
			}
			if list_changed {
				copy.slots[field.slot] = add_list(tree, rewritten[:])
				changed = true
			}
		}
	}
	return changed ? add_node(tree, copy) : root
}

// the statements of a loop over literal bounds, once for each value; not ok when it is something else or too long
@(private = "file")
loop_iterations :: proc(tree: ^Tree, item: Node_Id) -> (statements: []Node_Id, ok: bool) {
	if item == 0 || (tree.nodes[item].kind != .ForRange && tree.nodes[item].kind != .ForRangeInclusive) do return
	loop := tree.nodes[item]
	first, first_ok := integer_value(tree, Node_Id(loop.slots[0]))
	end, end_ok := integer_value(tree, Node_Id(loop.slots[1]))
	if !first_ok || !end_ok do return
	last := loop.kind == .ForRangeInclusive ? end : end - 1
	if last < first || last - first + 1 > UNROLL_LIMIT do return
	body := list_items(tree, tree.nodes[Node_Id(loop.slots[2])].slots[0])
	written := make([dynamic]Node_Id, 0, len(body) * int(last - first + 1), context.temp_allocator)
	for value in first ..= last {
		number := tree.nodes[Node_Id(loop.slots[0])]
		number.atom = intern(&tree.atoms, fmt.tprintf("%d", value))
		number_id := add_node(tree, number)
		for statement in body do append(&written, substitute(tree, statement, loop.atom, number_id))
	}
	return written[:], true
}

@(private = "file")
integer_value :: proc(tree: ^Tree, node: Node_Id) -> (value: i64, ok: bool) {
	if node == 0 || tree.nodes[node].kind != .IntegerLiteral do return
	return strconv.parse_i64(atom_text(tree, tree.nodes[node].atom))
}

// a copy of the subtree where the name `name` is `replacement`
@(private = "file")
substitute :: proc(tree: ^Tree, node: Node_Id, name: Atom, replacement: Node_Id) -> Node_Id {
	if node == 0 do return 0
	original := tree.nodes[node]
	if original.kind == .Identifier && original.atom == name do return replacement
	copy := original
	for field in FIELDS[original.kind] {
		switch field.kind {
		case .Atom:
		case .Child: copy.slots[field.slot] = u32(substitute(tree, Node_Id(original.slots[field.slot]), name, replacement))
		case .List:
			items := list_items(tree, original.slots[field.slot])
			copies := make([]Node_Id, len(items), context.temp_allocator)
			for item, index in items do copies[index] = substitute(tree, item, name, replacement)
			copy.slots[field.slot] = add_list(tree, copies)
		}
	}
	return add_node(tree, copy)
}
