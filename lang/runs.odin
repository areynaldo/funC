// Rendering with a map back to the tree: the text of a view and, for every node, the bytes it was
// printed as. A cursor position finds its node (`node_at`), a node finds its range (`node_range`),
// and `line_column` converts an offset for the editor. The editor's own coordinates (UTF-16) are
// worked out at the protocol boundary, from these byte offsets.
package lang

import "core:slice"
import "core:strings"

// the bytes one node was printed as. Runs are in print order, so they're sorted by `start` and a
// node's children follow it; `parent` is the index of the run that encloses it.
Run :: struct {
	start, end: u32,
	node:       Node_Id,
	parent:     u32, // index into runs, or NO_RUN
}

NO_RUN :: max(u32)

Render :: struct {
	text:   string,
	runs:   []Run,
	by_node: []u32, // per node: its run's index + 1, 0 for a node that wasn't printed
	lines:  []u32, // the offset each line starts at
}

// print `root` in `syntax` and keep where every node landed. Everything is allocated with `allocator`
render_tree :: proc(tree: ^Tree, syntax: ^Syntax, root: Node_Id, allocator := context.allocator) -> Render {
	zone(.Render)
	runs := make([dynamic]Run, 0, len(tree.nodes), allocator)
	printer := Printer {
		tree   = tree,
		syntax = syntax,
		output = strings.builder_make(allocator),
		runs   = &runs,
		parent = NO_RUN,
	}
	print_node(&printer, root)
	render := Render {
		text = strings.to_string(printer.output),
		runs = runs[:],
	}
	render.by_node = make([]u32, len(tree.nodes), allocator)
	for run, index in render.runs do render.by_node[run.node] = u32(index) + 1
	lines := make([dynamic]u32, 0, 64, allocator)
	append(&lines, 0)
	for character, offset in transmute([]u8)render.text do if character == '\n' do append(&lines, u32(offset + 1))
	render.lines = lines[:]
	return render
}

render_destroy :: proc(render: Render, allocator := context.allocator) {
	delete(render.text, allocator)
	delete(render.runs, allocator)
	delete(render.by_node, allocator)
	delete(render.lines, allocator)
}

// the innermost node whose text includes the byte at `offset`; 0 when nothing does
node_at :: proc(render: Render, offset: u32) -> Node_Id {
	// the last run that starts at or before the offset is the deepest of those starting there
	index, _ := slice.binary_search_by(render.runs, offset, proc(run: Run, offset: u32) -> slice.Ordering {
		return run.start <= offset ? .Less : .Greater
	})
	// it may have ended already: its parents, which began earlier, may not have
	for at := u32(index) - 1; at != NO_RUN && int(at) < len(render.runs); at = render.runs[at].parent {
		if render.runs[at].end > offset do return render.runs[at].node
	}
	return 0
}

// where a node was printed, and false for one that wasn't (nodes of a generic instance, say)
node_range :: proc(render: Render, node: Node_Id) -> (start, end: u32, ok: bool) {
	if int(node) >= len(render.by_node) || render.by_node[node] == 0 do return 0, 0, false
	run := render.runs[render.by_node[node] - 1]
	return run.start, run.end, true
}

// 0-based line and byte column of an offset
offset_position :: proc(render: Render, offset: u32) -> (line, column: u32) {
	index, found := slice.binary_search(render.lines, offset)
	if !found do index -= 1
	return u32(index), offset - render.lines[index]
}
