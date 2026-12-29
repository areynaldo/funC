// The editor's side of the page: one open document that stays between calls, and the edits a person makes to its tree.
//
// The text in the current view and the tree are one thing seen twice. A text edit parses the new text; an edit of the
// tree (move, delete, insert, rename) changes the tree, prints it in the current view and parses that again, so the
// positions the page highlights with are always the positions of the text on screen. Nodes are named by uid, which a
// parse keeps (identity.odin) and a printed-and-parsed edit carries over position by position.
//
// There are no strings across the boundary here either: the page reads tables straight out of wasm memory (see
// web/editor/editor.js): `snapshot` for the nodes, `tokens`, the atoms' bytes, and `report` for the problems.
package web

import "base:runtime"
import "core:fmt"
import "core:strings"

import "../lang"

Document :: struct {
	trees:        [2]lang.Tree, // the live one and the one the next parse goes into: uids carry from one to the other
	live:         int,
	root:         lang.Node_Id,
	text:         string, // what the document says in `view`; lives in the live tree's arena
	view:         ^lang.Syntax,
	syntax_errors: int, // how many of the problems are the text not being a program at all
}

document: Document

// per node of the table the page reads: node, uid, kind, parent row, field, item, start, end, atom start, atom length, flags
ROW_WIDTH :: 11
NO_PARENT :: max(u32)

// what a value that is still to be written is called
HOLE :: "_hole"

// the kinds whose first list is never empty
NEEDS_ITEM :: lang.NEEDS_FIRST_ITEM + bit_set[lang.Node_Kind]{.GenericType}

snapshot: [dynamic]u32
atom_bytes: [dynamic]u8
token_table: [dynamic]u32 // per token: start, length, kind and whether it declares, node
problem_report: strings.Builder // one problem per line: start, end, severity (0 syntax, 1 type, 2 warning), message, tab separated

// where a node sits: which parent holds it, in which of the parent's fields, and at which place if that field is a list
Placement :: struct {
	parent: lang.Node_Id,
	field:  int,
	item:   int,
}

init_document :: proc() {
	lang.tree_init(&document.trees[0])
	lang.tree_init(&document.trees[1])
	problem_report = strings.builder_make()
}

live_tree :: proc() -> ^lang.Tree {
	return &document.trees[document.live]
}

// ---- opening ----

// Parse `text` in `view` as the document. The uids of what is the same are kept: by structure for text the person typed,
// by position for text that is the print of an edit. -1 when the text can't be read at all (the document stays as it was),
// else how many problems there are
open_text :: proc(text: string, view: ^lang.Syntax, by_position: bool) -> int {
	previous := live_tree()
	fresh := &document.trees[1 - document.live]
	lang.tree_reset(fresh)
	source := strings.clone(text, lang.tree_allocator(fresh))
	root, diagnostics := lang.parse(fresh, view, source)
	strings.builder_reset(&problem_report)
	if root == 0 {
		write_problems(source, diagnostics[:], view, 0)
		return -1
	}
	fresh.next_uid = max(fresh.next_uid, previous.next_uid)
	switch {
	case document.root == 0:
		lang.assign_uids(fresh, root)
	case by_position:
		resize(&fresh.uids, len(fresh.nodes))
		for &uid in fresh.uids do uid = 0
		resize(&previous.uids, len(previous.nodes))
		carry_uids(previous, document.root, fresh, root)
		number_unset(fresh)
	case:
		lang.assign_uids(fresh, root, previous, document.root)
	}
	document.live = 1 - document.live
	document.root, document.text, document.view = root, source, view
	document.syntax_errors = len(diagnostics)
	write_problems(source, diagnostics[:], view, 0)
	if len(diagnostics) == 0 do check_document(source, view)
	return strings.builder_len(problem_report) == 0 ? 0 : count_lines(strings.to_string(problem_report))
}

// the same node in the same place of two trees that are the same program: the second keeps the first's uids
carry_uids :: proc(previous: ^lang.Tree, previous_node: lang.Node_Id, fresh: ^lang.Tree, fresh_node: lang.Node_Id) {
	if previous_node == 0 || fresh_node == 0 do return
	kind := previous.nodes[previous_node].kind
	if kind != fresh.nodes[fresh_node].kind do return
	fresh.uids[fresh_node] = previous.uids[previous_node]
	for field in lang.FIELDS[kind] {
		switch field.kind {
		case .Atom:
		case .Child:
			carry_uids(previous, lang.Node_Id(previous.nodes[previous_node].slots[field.slot]), fresh, lang.Node_Id(fresh.nodes[fresh_node].slots[field.slot]))
		case .List:
			before := lang.list_items(previous, previous.nodes[previous_node].slots[field.slot])
			after := lang.list_items(fresh, fresh.nodes[fresh_node].slots[field.slot])
			for index in 0 ..< min(len(before), len(after)) do carry_uids(previous, before[index], fresh, after[index])
		}
	}
}

number_unset :: proc(tree: ^lang.Tree) {
	for &uid in tree.uids[1:] do if uid == 0 {
		tree.next_uid += 1
		uid = tree.next_uid
	}
}

// what the checker says about the program, from a copy of it: checking expands macros and adds instances to the tree it
// runs on, and the document's tree has to stay the program as written. The same text parses to the same node numbers, so
// the types it finds belong to the document's nodes too (see `type_of`)
check_document :: proc(source: string, view: ^lang.Syntax) {
	lang.tree_reset(&tree)
	root, diagnostics := lang.parse(&tree, view, strings.clone(source, lang.tree_allocator(&tree)))
	if root == 0 || len(diagnostics) > 0 do return
	project: lang.Project
	root = lang.resolve_packages(&tree, root, &project, &diagnostics)
	if len(diagnostics) == 0 do root = lang.expand_macros(&tree, root, &diagnostics)
	if len(diagnostics) == 0 do lang.check(&tree, root, &diagnostics)
	write_problems(source, diagnostics[:], view, 1)
	write_problems(source, tree.warnings[:], view, 2)
}

write_problems :: proc(source: string, diagnostics: []lang.Diagnostic, view: ^lang.Syntax, severity: int) {
	for diagnostic in diagnostics {
		message, _ := strings.replace_all(lang.diagnostic_text(diagnostic, view, context.temp_allocator), "\n", " ", context.temp_allocator)
		message, _ = strings.replace_all(message, "\t", " ", context.temp_allocator)
		fmt.sbprintf(&problem_report, "%d\t%d\t%d\t%s\n", diagnostic.start, min(diagnostic.end, u32(len(source))), severity, message)
	}
}

count_lines :: proc(text: string) -> int {
	count := 0
	for character in transmute([]u8)text do if character == '\n' do count += 1
	return count
}

// print the tree in `view` and read that back: how an edit of the tree becomes text. A print that can't be read again
// leaves the document as it was
commit :: proc(view: ^lang.Syntax) -> bool {
	live := live_tree()
	text := lang.print_tree(live, view, document.root, context.temp_allocator)
	before_root, before_text, before_view, before_live := document.root, document.text, document.view, document.live
	if open_text(text, view, true) < 0 || document.syntax_errors > 0 {
		// the printed edit did not read back: go back to the text before it
		document.live, document.root, document.text, document.view = before_live, before_root, before_text, before_view
		open_text(before_text, before_view, false)
		return false
	}
	return true
}

// ---- exports: the document ----

@(export)
doc_open :: proc "c" (text_pointer: [^]u8, text_length: int, view_pointer: [^]u8, view_length: int) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	view := lang.find_syntax(string(view_pointer[:view_length]))
	if view == nil do return -1
	return open_text(string(text_pointer[:text_length]), view, false)
}

// show the same program in another view
@(export)
doc_view :: proc "c" (view_pointer: [^]u8, view_length: int) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	view := lang.find_syntax(string(view_pointer[:view_length]))
	if view == nil || document.root == 0 || document.syntax_errors > 0 do return -1
	return commit(view) ? 0 : -1
}

@(export)
doc_text_pointer :: proc "c" () -> rawptr {
	return raw_data(document.text)
}

@(export)
doc_text_length :: proc "c" () -> int {
	return len(document.text)
}

@(export)
doc_syntax_errors :: proc "c" () -> int {
	return document.syntax_errors
}

@(export)
report_pointer :: proc "c" () -> rawptr {
	return raw_data(problem_report.buf)
}

@(export)
report_length :: proc "c" () -> int {
	return len(problem_report.buf)
}

// ---- exports: tables the page reads ----

// every node under the root in preorder, ROW_WIDTH numbers each, a node's children after it and in the order they are written
@(export)
doc_snapshot :: proc "c" () -> int {
	context = runtime.default_context()
	clear(&snapshot)
	clear(&atom_bytes)
	if document.root != 0 do snapshot_node(live_tree(), document.root, NO_PARENT, 0xffff, 0)
	return len(snapshot) / ROW_WIDTH
}

snapshot_node :: proc(tree: ^lang.Tree, node_id: lang.Node_Id, parent_row: u32, field, item: int) {
	node := tree.nodes[node_id]
	row := u32(len(snapshot) / ROW_WIDTH)
	atom_start := u32(len(atom_bytes))
	if node.atom != 0 do append(&atom_bytes, ..transmute([]u8)lang.atom_text(tree, node.atom))
	flags := transmute(u8)node.flags
	append(&snapshot, u32(node_id), u32(lang.uid_of(tree, node_id)), u32(node.kind), parent_row, u32(field), u32(item))
	append(&snapshot, node.start, node.end, atom_start, u32(len(atom_bytes)) - atom_start, u32(flags))
	for field_definition, field_index in lang.FIELDS[node.kind] {
		switch field_definition.kind {
		case .Atom:
		case .Child:
			child := lang.Node_Id(node.slots[field_definition.slot])
			if child != 0 do snapshot_node(tree, child, row, field_index, 0)
		case .List:
			for child, child_index in lang.list_items(tree, node.slots[field_definition.slot]) {
				snapshot_node(tree, child, row, field_index, child_index)
			}
		}
	}
}

@(export)
snapshot_pointer :: proc "c" () -> rawptr {
	return raw_data(snapshot)
}

@(export)
atoms_pointer :: proc "c" () -> rawptr {
	return raw_data(atom_bytes)
}

// what each piece of text is, 5 numbers each: start, length, kind, whether it declares a name, node. Sorted by start
@(export)
doc_tokens :: proc "c" () -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	clear(&token_table)
	tokens := lang.semantic_tokens(live_tree(), context.temp_allocator)
	for token in tokens do append(&token_table, token.start, token.length, u32(token.kind), token.declaration ? 1 : 0, u32(token.node))
	return len(tokens)
}

@(export)
tokens_pointer :: proc "c" () -> rawptr {
	return raw_data(token_table)
}

// the type the checker found for a node of the document, as text; "" when there is none (the program does not check)
@(export)
type_of :: proc "c" (node_id: u32) -> int {
	context = runtime.default_context()
	text := ""
	if int(node_id) < len(tree.types) && int(node_id) < len(tree.nodes) && tree.types[node_id] != 0 {
		text = lang.type_text(&tree, tree.types[node_id], context.temp_allocator)
	}
	set_result(text, "")
	free_all(context.temp_allocator)
	return len(result)
}

// every node kind with its fields, and the sets of kinds the page colours by, as JSON: written once at start
@(export)
schema_json :: proc "c" () -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	builder := strings.builder_make(context.temp_allocator)
	strings.write_string(&builder, `{"kinds":[`)
	for kind in lang.Node_Kind {
		if kind != .None do strings.write_byte(&builder, ',')
		fmt.sbprintf(&builder, `{{"name":%q,"fields":[`, lang.KIND_NAMES[kind])
		for field, index in lang.FIELDS[kind] {
			if index > 0 do strings.write_byte(&builder, ',')
			fmt.sbprintf(&builder, `{{"name":%q,"kind":%d,"slot":%d,"optional":%v,"allow":`, field.name, int(field.kind), field.slot, field.optional)
			write_kind_set(&builder, field.allow)
			strings.write_byte(&builder, '}')
		}
		strings.write_string(&builder, "]}")
	}
	strings.write_string(&builder, `],"expression":`)
	write_kind_set(&builder, lang.EXPRESSION)
	strings.write_string(&builder, `,"type":`)
	write_kind_set(&builder, lang.TYPE)
	strings.write_string(&builder, `,"statement":`)
	write_kind_set(&builder, lang.STATEMENT)
	strings.write_string(&builder, `,"declaration":`)
	write_kind_set(&builder, lang.DECLARATION)
	strings.write_string(&builder, `,"needs_item":`)
	write_kind_set(&builder, lang.NEEDS_FIRST_ITEM + {.GenericType})
	strings.write_string(&builder, "}")
	set_result(strings.to_string(builder), "")
	return len(result)
}

write_kind_set :: proc(builder: ^strings.Builder, kinds: bit_set[lang.Node_Kind]) {
	strings.write_byte(builder, '[')
	first := true
	for kind in kinds {
		if !first do strings.write_byte(builder, ',')
		first = false
		fmt.sbprintf(builder, "%d", int(kind))
	}
	strings.write_byte(builder, ']')
}

// ---- exports: edits of the tree ----
//
// Each takes uids and returns 0 when it changed the document, else why not: 1 no such node, 2 the place does not take it,
// 3 it would go inside itself, 4 it can't leave where it is, 5 the result is not a program in this view

EDIT_OK :: 0
EDIT_NO_NODE :: 1
EDIT_NOT_ALLOWED :: 2
EDIT_INSIDE_ITSELF :: 3
EDIT_STUCK :: 4
EDIT_UNREADABLE :: 5

// Move `uid` into field `field` of `parent_uid`: at place `index` if it is a list (counted before the node leaves its own,
// so the page can say "before item 3" without knowing where the node was), in place of what is there if it is a single child.
// What it replaces trades places with it when its old place takes that, so a drop on an occupied slot swaps
@(export)
edit_move :: proc "c" (uid: u32, parent_uid: u32, field: int, index: int) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	tree := live_tree()
	node, parent := lang.find_uid(tree, lang.Node_Uid(uid)), lang.find_uid(tree, lang.Node_Uid(parent_uid))
	if node == 0 || parent == 0 || node == document.root do return EDIT_NO_NODE
	if !takes(tree, parent, field, tree.nodes[node].kind) do return EDIT_NOT_ALLOWED
	placements := place_all(tree, document.root, context.temp_allocator)
	if is_inside(placements, parent, node) do return EDIT_INSIDE_ITSELF
	here := placements[node]
	// the child that is there now and the node's own old place, before either changes
	definition := lang.FIELDS[tree.nodes[parent].kind][field]
	occupant := definition.kind == .Child ? lang.Node_Id(tree.nodes[parent].slots[definition.slot]) : lang.Node_Id(0)
	swap := occupant != 0 && occupant != node && lang.FIELDS[tree.nodes[here.parent].kind][here.field].kind == .Child &&
		takes(tree, here.parent, here.field, tree.nodes[occupant].kind) && !is_inside(placements, node, occupant)
	place := index
	if here.parent == parent && here.field == field && here.item < index do place -= 1
	if swap {
		set_child(tree, here.parent, here.field, occupant)
	} else if !remove_node(tree, here) {
		return EDIT_STUCK
	}
	put_node(tree, parent, field, place, node)
	return commit(document.view) ? EDIT_OK : EDIT_UNREADABLE
}

// take a node out: from a list, an optional slot, or leaving a hole where a value is needed
@(export)
edit_delete :: proc "c" (uid: u32) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	tree := live_tree()
	node := lang.find_uid(tree, lang.Node_Uid(uid))
	if node == 0 || node == document.root do return EDIT_NO_NODE
	placements := place_all(tree, document.root, context.temp_allocator)
	if !remove_node(tree, placements[node]) do return EDIT_STUCK
	return commit(document.view) ? EDIT_OK : EDIT_UNREADABLE
}

// a new node of `kind`, made of holes and plain defaults, into a field like `edit_move`
@(export)
edit_insert :: proc "c" (kind: int, parent_uid: u32, field: int, index: int) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	tree := live_tree()
	parent := lang.find_uid(tree, lang.Node_Uid(parent_uid))
	if parent == 0 || kind <= 0 || kind > int(max(lang.Node_Kind)) do return EDIT_NO_NODE
	if !takes(tree, parent, field, lang.Node_Kind(kind)) do return EDIT_NOT_ALLOWED
	put_node(tree, parent, field, index, default_node(tree, lang.Node_Kind(kind)))
	return commit(document.view) ? EDIT_OK : EDIT_UNREADABLE
}

// a copy of a list item right after it
@(export)
edit_duplicate :: proc "c" (uid: u32) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	tree := live_tree()
	node := lang.find_uid(tree, lang.Node_Uid(uid))
	if node == 0 || node == document.root do return EDIT_NO_NODE
	placements := place_all(tree, document.root, context.temp_allocator)
	here := placements[node]
	if lang.FIELDS[tree.nodes[here.parent].kind][here.field].kind != .List do return EDIT_NOT_ALLOWED
	put_node(tree, here.parent, here.field, here.item + 1, copy_node(tree, node))
	return commit(document.view) ? EDIT_OK : EDIT_UNREADABLE
}

// give a node new text: a name, a number, a string
@(export)
edit_atom :: proc "c" (uid: u32, text_pointer: [^]u8, text_length: int) -> int {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	tree := live_tree()
	node := lang.find_uid(tree, lang.Node_Uid(uid))
	if node == 0 do return EDIT_NO_NODE
	tree.nodes[node].atom = lang.intern(&tree.atoms, string(text_pointer[:text_length]))
	return commit(document.view) ? EDIT_OK : EDIT_UNREADABLE
}

// ---- how a tree is changed ----

// whether field `field` of `parent` is one that holds this kind
takes :: proc(tree: ^lang.Tree, parent: lang.Node_Id, field: int, kind: lang.Node_Kind) -> bool {
	fields := lang.FIELDS[tree.nodes[parent].kind]
	if field < 0 || field >= len(fields) do return false
	return fields[field].kind != .Atom && kind in fields[field].allow
}

// where every node under `root` is held; indexed by node
place_all :: proc(tree: ^lang.Tree, root: lang.Node_Id, allocator: runtime.Allocator) -> []Placement {
	placements := make([]Placement, len(tree.nodes), allocator)
	place_children(tree, root, placements)
	return placements
}

place_children :: proc(tree: ^lang.Tree, parent: lang.Node_Id, placements: []Placement) {
	node := tree.nodes[parent]
	for definition, field in lang.FIELDS[node.kind] {
		switch definition.kind {
		case .Atom:
		case .Child:
			child := lang.Node_Id(node.slots[definition.slot])
			if child == 0 do continue
			placements[child] = {parent, field, 0}
			place_children(tree, child, placements)
		case .List:
			for child, item in lang.list_items(tree, node.slots[definition.slot]) {
				placements[child] = {parent, field, item}
				place_children(tree, child, placements)
			}
		}
	}
}

// whether `node` is `ancestor` or somewhere below it
is_inside :: proc(placements: []Placement, node, ancestor: lang.Node_Id) -> bool {
	for at := node; at != 0; at = placements[at].parent {
		if at == ancestor do return true
	}
	return false
}

set_child :: proc(tree: ^lang.Tree, parent: lang.Node_Id, field: int, child: lang.Node_Id) {
	tree.nodes[parent].slots[lang.FIELDS[tree.nodes[parent].kind][field].slot] = u32(child)
}

// the node's list or slot without it. A value that is needed is not left empty: a hole stands in for it
remove_node :: proc(tree: ^lang.Tree, here: Placement) -> bool {
	kind := tree.nodes[here.parent].kind
	definition := lang.FIELDS[kind][here.field]
	if definition.kind == .Child {
		switch {
		case definition.optional:
			set_child(tree, here.parent, here.field, 0)
		case .Identifier in definition.allow:
			set_child(tree, here.parent, here.field, new_hole(tree))
		case:
			return false
		}
		return true
	}
	items := lang.list_items(tree, tree.nodes[here.parent].slots[definition.slot])
	if len(items) == 1 && kind in NEEDS_ITEM do return false
	kept := make([dynamic]lang.Node_Id, 0, len(items), context.temp_allocator)
	for item, index in items do if index != here.item do append(&kept, item)
	tree.nodes[here.parent].slots[definition.slot] = lang.add_list(tree, kept[:])
	return true
}

// into a list at a place, or in place of a single child
put_node :: proc(tree: ^lang.Tree, parent: lang.Node_Id, field, index: int, node: lang.Node_Id) {
	definition := lang.FIELDS[tree.nodes[parent].kind][field]
	if definition.kind == .Child {
		set_child(tree, parent, field, node)
		return
	}
	items := lang.list_items(tree, tree.nodes[parent].slots[definition.slot])
	at := clamp(index, 0, len(items))
	grown := make([dynamic]lang.Node_Id, 0, len(items) + 1, context.temp_allocator)
	append(&grown, ..items[:at])
	append(&grown, node)
	append(&grown, ..items[at:])
	tree.nodes[parent].slots[definition.slot] = lang.add_list(tree, grown[:])
}

// a name that stands for a value still to be written, like Hazel's `?`. Every view reads `_hole` as a name (a bare `_` is not one in lisp and gdscript)
new_hole :: proc(tree: ^lang.Tree) -> lang.Node_Id {
	return lang.add_node(tree, lang.Node{kind = .Identifier, atom = lang.intern(&tree.atoms, HOLE)})
}

// the node and everything under it again, as new nodes without a uid or a comment
copy_node :: proc(tree: ^lang.Tree, node_id: lang.Node_Id) -> lang.Node_Id {
	node := tree.nodes[node_id]
	duplicate := lang.Node{kind = node.kind, atom = node.atom, flags = node.flags - {.Blank_Before}, spelling = node.spelling}
	for definition in lang.FIELDS[node.kind] {
		switch definition.kind {
		case .Atom:
		case .Child:
			child := lang.Node_Id(node.slots[definition.slot])
			if child != 0 do duplicate.slots[definition.slot] = u32(copy_node(tree, child))
		case .List:
			items := lang.list_items(tree, node.slots[definition.slot])
			copies := make([dynamic]lang.Node_Id, 0, len(items), context.temp_allocator)
			for item in items do append(&copies, copy_node(tree, item))
			duplicate.slots[definition.slot] = lang.add_list(tree, copies[:])
		}
	}
	return lang.add_node(tree, duplicate)
}

// A node of `kind` with what it needs: holes for the values, `i32` for the types, an empty block for a body. The fields
// say what that is, so there is no list of kinds here
default_node :: proc(tree: ^lang.Tree, kind: lang.Node_Kind) -> lang.Node_Id {
	node := lang.Node{kind = kind}
	for definition in lang.FIELDS[kind] {
		switch definition.kind {
		case .Atom:
			node.atom = lang.intern(&tree.atoms, default_text(kind, definition.name))
		case .Child:
			if !definition.optional do node.slots[definition.slot] = u32(default_child(tree, definition))
		case .List:
			needs_item := kind in NEEDS_ITEM || (kind == .Case && definition.name == "values") || definition.name == "cases"
			if !needs_item || definition.optional do continue
			first := default_child(tree, definition)
			node.slots[definition.slot] = lang.add_list(tree, []lang.Node_Id{first})
		}
	}
	return lang.add_node(tree, node)
}

default_child :: proc(tree: ^lang.Tree, definition: lang.Field) -> lang.Node_Id {
	allow := definition.allow
	switch {
	case .Block in allow:
		return default_node(tree, .Block)
	case .Case in allow:
		return default_node(tree, .Case)
	case .Identifier in allow, allow & lang.EXPRESSION != {}:
		return new_hole(tree)
	case .Type in allow:
		return default_node(tree, .Type)
	}
	for kind in allow do return default_node(tree, kind)
	return 0
}

default_text :: proc(kind: lang.Node_Kind, field_name: string) -> string {
	#partial switch kind {
	case .Identifier:     return HOLE
	case .Type:           return "i32"
	case .PolymorphicType: return "T"
	case .IntegerLiteral: return "0"
	case .FloatLiteral:   return "0.0"
	case .StringLiteral:  return ""
	case .CharLiteral:    return "a"
	case .Selector, .FieldInit: return "field"
	case .EnumMember:     return "Member"
	case .Import:         return "core:fmt"
	case .File:           return "main"
	}
	switch field_name {
	case "variable": return "i"
	case "binding":  return "it"
	}
	return kind == .Parameter ? "x" : "name"
}
