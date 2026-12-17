// Packages written in funC: `import "vendor:raylib"` brings in the declarations of raylib.fodin
// (or raylib in any view: .frs, .fpy, ...). They are ordinary funC: `#foreign` declarations that say
// what a C library has, `#link` lines that say what to link, and procedures of their own. A binding
// is written once, in whichever view its author likes, and used from every view.
//
//     import "vendor:raylib"
//
//     main :: proc() {
//         InitWindow(800, 450, "hello")      // names come in as they are written in the package
//     }
//
// Where a package is looked for: the folders in the project's `packages` setting, then the bindings
// that come with funC (the `vendor` folder of its sources). `core:fmt` and the other built-in
// packages are not files and are not looked up here.
package lang

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// bindings that ship with funC
VENDOR_FILES := #load_directory("../vendor")

// A package's text, and the name of the file it came from (its extension says the view)
find_package_file :: proc(project: ^Project, name: string, allocator := context.temp_allocator) -> (text, file: string, found: bool) {
	for directory in project.package_dirs {
		for syntax in syntaxes {
			candidate, _ := filepath.join({project_path(project, directory), strings.concatenate({name, syntax.extension}, allocator)}, allocator)
			if data, err := os.read_entire_file_from_path(candidate, allocator); err == nil do return string(data), candidate, true
		}
	}
	for vendored in VENDOR_FILES {
		if strings.has_prefix(vendored.name, name) && filepath.stem(vendored.name) == name && find_syntax_for_path(vendored.name) != nil {
			return string(vendored.data), vendored.name, true
		}
	}
	return "", "", false
}

// The file with each file package it imports brought in: its declarations go first and the import is
// gone, so the checker and the backends see one program. `root` itself when there is nothing to bring in.
// A package that can't be found is left alone: the checker says there is no such package.
resolve_packages :: proc(tree: ^Tree, root: Node_Id, project: ^Project, diagnostics: ^[dynamic]Diagnostic) -> Node_Id {
	if root == 0 do return root
	scratch := scratch_begin()
	defer scratch_end(scratch)
	loaded := make(map[string]bool, scratch.allocator)
	items := make([dynamic]Node_Id, scratch.allocator)
	changed := gather_package_items(tree, list_items(tree, tree.nodes[root].slots[0]), project, diagnostics, &loaded, &items)
	if !changed do return root
	file := tree.nodes[root]
	file.slots[0] = add_list(tree, items[:])
	return add_node(tree, file)
}

@(private = "file")
gather_package_items :: proc(tree: ^Tree, source: []Node_Id, project: ^Project, diagnostics: ^[dynamic]Diagnostic, loaded: ^map[string]bool, into: ^[dynamic]Node_Id) -> (changed: bool) {
	for item in source {
		declaration := unwrap(tree, item)
		if declaration == 0 || tree.nodes[declaration].kind != .Import {
			append(into, item)
			continue
		}
		path := atom_text(tree, tree.nodes[declaration].atom)
		colon := strings.index_byte(path, ':')
		if colon < 0 || find_package(path) != nil {
			append(into, item)
			continue
		}
		name := path[colon + 1:]
		text, file, found := find_package_file(project, name)
		if !found {
			append(into, item) // the checker reports it
			continue
		}
		changed = true
		if loaded[path] do continue // brought in already, by this file or by another package
		loaded[path] = true

		syntax := find_syntax_for_path(file)
		first_node, tokens := len(tree.nodes), len(tree.tokens)
		package_root, errors := parse(tree, syntax, strings.clone(text, tree_allocator(tree)))
		resize(&tree.tokens, tokens)
		if len(errors) > 0 {
			line, _ := line_column(text, errors[0].start)
			append(diagnostics, Diagnostic{
				code   = .Type_Error,
				start  = tree.nodes[declaration].start,
				end    = tree.nodes[declaration].end,
				detail = fmt.aprintf("the package `%s` has an error (%s, line %d): %s", name, filepath.base(file), line, diagnostic_message(errors[0]), allocator = tree_allocator(tree)),
			})
			continue
		}
		// its nodes have no place in this file: they say they are at the import
		for index in first_node ..< len(tree.nodes) do tree.nodes[index].start, tree.nodes[index].end = tree.nodes[declaration].start, tree.nodes[declaration].end
		gather_package_items(tree, list_items(tree, tree.nodes[package_root].slots[0]), project, diagnostics, loaded, into)
	}
	return
}
