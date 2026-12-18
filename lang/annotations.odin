// Annotations: data a plugin or a directive puts on nodes without a node kind or a syntax change.
// A plugin registers a key and what its values are (`register_annotation_key`); a tree then holds one table
// per key, sorted by `Node_Uid`, so it survives a re-parse (identity.odin) and a pass over one key reads
// two flat arrays. A directive whose name is a registered key is kept as data: `#owner("ana") name :: proc() {}`
// annotates the procedure (`collect_directive_annotations`).
package lang

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:sync"

// what the values of a key are
Annotation_Kind :: enum u8 {
	Flag, // present or not: `#hot`
	Integer, // `#priority(3)`
	Text, // `#owner("ana")`: an atom
}

Annotation_Key_Id :: distinct u32

Annotation_Key :: struct {
	name: string,
	kind: Annotation_Kind,
}

MAX_ANNOTATION_KEYS :: 256

// Every registered key, for the life of the process. A key's id is where it is here, so a tree's tables are indexed
// by it. A fixed array that only fills up: an entry never moves, so threads read the first `annotation_key_count` of
// them without a lock (see registered_keys), and only registering takes one.
@(private = "file")
annotation_key_storage: [MAX_ANNOTATION_KEYS]Annotation_Key
@(private = "file")
annotation_key_count: int
@(private = "file")
annotation_key_lock: sync.Mutex

// the keys registered so far
registered_keys :: proc() -> []Annotation_Key {
	return annotation_key_storage[:sync.atomic_load(&annotation_key_count)]
}

// Registers `name`, or finds it again. False when the name is taken by a key with another kind of value, or when
// MAX_ANNOTATION_KEYS keys exist already.
register_annotation_key :: proc(name: string, kind: Annotation_Kind) -> (id: Annotation_Key_Id, ok: bool) {
	sync.guard(&annotation_key_lock)
	if id, found := find_annotation_key(name); found do return id, annotation_key_storage[id].kind == kind
	count := annotation_key_count
	if count == MAX_ANNOTATION_KEYS do return 0, false
	annotation_key_storage[count] = Annotation_Key{name = clone_long_lived(name), kind = kind}
	sync.atomic_store(&annotation_key_count, count + 1) // after the entry is written: this is what lets a reader see it
	return Annotation_Key_Id(count), true
}

find_annotation_key :: proc(name: string) -> (Annotation_Key_Id, bool) {
	for key, index in registered_keys() do if key.name == name do return Annotation_Key_Id(index), true
	return 0, false
}

// The uids that carry one key, ascending, and each one's value. A flag has no value to keep, a number is
// stored as is and a text as its atom
Annotation_Table :: struct {
	uids:   [dynamic]Node_Uid,
	values: [dynamic]i64,
}

// the table of `key` in `tree`, if anything was ever put in it
@(private = "file")
table_of :: proc(tree: ^Tree, key: Annotation_Key_Id) -> ^Annotation_Table {
	return int(key) < len(tree.annotations) ? &tree.annotations[key] : nil
}

// Puts `value` on `node` under `key`, replacing what was there. False when the node has no uid yet
// (assign_uids has not run) or the key is not registered.
annotate :: proc(tree: ^Tree, node: Node_Id, key: Annotation_Key_Id, value: i64 = 1) -> bool {
	uid := uid_of(tree, node)
	if uid == 0 || int(key) >= len(registered_keys()) do return false
	if int(key) >= len(tree.annotations) {
		allocator := tree_allocator(tree)
		for len(tree.annotations) <= int(key) {
			append(&tree.annotations, Annotation_Table{make([dynamic]Node_Uid, allocator), make([dynamic]i64, allocator)})
		}
	}
	table := &tree.annotations[key]
	index, found := slice.binary_search(table.uids[:], uid)
	if found {
		table.values[index] = value
	} else {
		inject_at(&table.uids, index, uid)
		inject_at(&table.values, index, value)
	}
	return true
}

// `annotate` for a key of Text: the text is interned in the tree
annotate_text :: proc(tree: ^Tree, node: Node_Id, key: Annotation_Key_Id, text: string) -> bool {
	return annotate(tree, node, key, i64(intern(&tree.atoms, text)))
}

annotation :: proc(tree: ^Tree, node: Node_Id, key: Annotation_Key_Id) -> (value: i64, found: bool) {
	table := table_of(tree, key)
	if table == nil do return 0, false
	index, present := slice.binary_search(table.uids[:], uid_of(tree, node))
	if !present || uid_of(tree, node) == 0 do return 0, false
	return table.values[index], true
}

annotation_text :: proc(tree: ^Tree, node: Node_Id, key: Annotation_Key_Id) -> (text: string, found: bool) {
	value := annotation(tree, node, key) or_return
	return atom_text(tree, Atom(value)), true
}

remove_annotation :: proc(tree: ^Tree, node: Node_Id, key: Annotation_Key_Id) -> bool {
	table := table_of(tree, key)
	if table == nil do return false
	index, present := slice.binary_search(table.uids[:], uid_of(tree, node))
	if !present || uid_of(tree, node) == 0 do return false
	ordered_remove(&table.uids, index)
	ordered_remove(&table.values, index)
	return true
}

// How many nodes carry `key`
annotation_count :: proc(tree: ^Tree, key: Annotation_Key_Id) -> int {
	table := table_of(tree, key)
	return table == nil ? 0 : len(table.uids)
}

// Reads one table in step with a walk over nodes, instead of a search for every node. Nodes asked for in
// ascending uid order cost a step each, in any other order a binary search: it is always right.
Annotation_Cursor :: struct {
	table:    ^Annotation_Table,
	position: int,
}

annotation_cursor :: proc(tree: ^Tree, key: Annotation_Key_Id) -> Annotation_Cursor {
	return {table = table_of(tree, key)}
}

cursor_value :: proc(cursor: ^Annotation_Cursor, uid: Node_Uid) -> (value: i64, found: bool) {
	table := cursor.table
	if table == nil || uid == 0 || len(table.uids) == 0 do return 0, false
	if cursor.position >= len(table.uids) || table.uids[cursor.position] > uid {
		// asked out of order: start over from where the uid belongs
		cursor.position, _ = slice.binary_search(table.uids[:], uid)
		if cursor.position >= len(table.uids) do return 0, false
	}
	for cursor.position < len(table.uids) && table.uids[cursor.position] < uid do cursor.position += 1
	if cursor.position < len(table.uids) && table.uids[cursor.position] == uid do return table.values[cursor.position], true
	return 0, false
}

// Carries what `previous` had over to `tree`, the tree it was parsed into after an edit. Only nodes that
// kept their uid keep their annotations (run assign_uids with `previous` first); the rest are dropped.
carry_annotations :: proc(tree, previous: ^Tree) {
	if len(previous.annotations) == 0 do return
	scratch := scratch_begin()
	defer scratch_end(scratch)
	alive := make(map[Node_Uid]bool, len(tree.uids), scratch.allocator)
	for uid in tree.uids do if uid != 0 do alive[uid] = true
	allocator := tree_allocator(tree)
	clear(&tree.annotations)
	for old in previous.annotations {
		carried := Annotation_Table{make([dynamic]Node_Uid, allocator), make([dynamic]i64, allocator)}
		for uid, index in old.uids do if alive[uid] {
			append(&carried.uids, uid)
			append(&carried.values, old.values[index])
		}
		append(&tree.annotations, carried)
	}
	// texts are atoms of their own tree: rewrite them for this one
	for key, id in registered_keys() do if key.kind == .Text && id < len(tree.annotations) {
		table := &tree.annotations[id]
		for &value in table.values do value = i64(intern(&tree.atoms, atom_text(previous, Atom(value))))
	}
}

// Keeps the directives whose name is a registered key as annotations on what they are in front of:
// `#owner("ana") main :: proc() {}`. Gives the nodes uids first if they have none. The checker has already
// said what is wrong with the arguments (check_annotation_directive), so a directive that is wrong is skipped.
collect_directive_annotations :: proc(tree: ^Tree, root: Node_Id) {
	if root == 0 do return
	if len(tree.uids) != len(tree.nodes) do assign_uids(tree, root)
	for index in 1 ..< len(tree.nodes) {
		node := tree.nodes[index]
		if node.kind != .Directive || node.slots[1] == 0 do continue
		key, is_key := find_annotation_key(atom_text(tree, node.atom))
		if !is_key do continue
		target := unwrap(tree, Node_Id(index))
		arguments := list_items(tree, node.slots[0])
		kind := registered_keys()[key].kind
		if target == 0 || !annotation_arguments_fit(tree, kind, arguments) do continue
		switch kind {
		case .Flag:    annotate(tree, target, key)
		case .Integer: value, _ := parse_integer(atom_text(tree, tree.nodes[arguments[0]].atom)); annotate(tree, target, key, value)
		case .Text:    annotate_text(tree, target, key, atom_text(tree, tree.nodes[arguments[0]].atom))
		}
	}
}

// a flag takes nothing, a number one integer literal, a text one string literal
annotation_arguments_fit :: proc(tree: ^Tree, kind: Annotation_Kind, arguments: []Node_Id) -> bool {
	switch kind {
	case .Flag:    return len(arguments) == 0
	case .Integer: return len(arguments) == 1 && tree.nodes[arguments[0]].kind == .IntegerLiteral
	case .Text:    return len(arguments) == 1 && tree.nodes[arguments[0]].kind == .StringLiteral
	}
	return false
}

// A directive that is not one of ours, but whose name is a registered key: it only has to fit the key
check_annotation_directive :: proc(checker: ^Checker, directive: Node_Id, key: Annotation_Key_Id) {
	tree := checker.tree
	info := registered_keys()[key]
	arguments := list_items(tree, tree.nodes[directive].slots[0])
	if !annotation_arguments_fit(tree, info.kind, arguments) {
		what := [Annotation_Kind]string{.Flag = "takes no arguments", .Integer = "takes one integer", .Text = "takes one string"}
		type_error(checker, directive, "`#%s` %s", info.name, what[info.kind])
	}
	if tree.nodes[directive].slots[1] == 0 do type_error(checker, directive, "`#%s` goes in front of a declaration or statement", info.name)
}

@(private = "file")
clone_long_lived :: proc(text: string) -> string {
	copy, _ := runtime.make_slice([]u8, len(text), long_lived_allocator())
	runtime.copy(copy, transmute([]u8)text)
	return string(copy)
}
