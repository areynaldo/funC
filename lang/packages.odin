// Packages written in funC: `import "vendor:raylib"` brings in the declarations of raylib.func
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
// With an alias the names stay behind it: `import rl "vendor:raylib"` and then `rl.InitWindow(...)`,
// `rl.Color{...}`. The package's own code still says `Color`: every declaration is tagged with its
// package (tree.packages) and the checker looks a name up in its own package first.
//
// Where a package is looked for: the folders in the project's `packages` setting, then the bindings
// that come with funC (the `vendor` folder of its sources). `core:fmt` and the other built-in
// packages are not files and are not looked up here.
package lang

import "core:fmt"
import "core:strings"

// bindings that ship with funC
VENDOR_FILES := #load_directory("../vendor")

// A package's text, and the name of the file it came from (its extension says the view)
find_package_file :: proc(project: ^Project, name: string, allocator := context.temp_allocator) -> (text, file: string, found: bool) {
	if text, file, found := read_package_directories(project, name, allocator); found do return text, file, true
	for vendored in VENDOR_FILES {
		if strings.has_prefix(vendored.name, name) && path_stem(vendored.name) == name && find_syntax_for_path(vendored.name) != nil {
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
	loaded := make(map[string]string, scratch.allocator) // path -> the name it was imported under
	items := make([dynamic]Node_Id, scratch.allocator)
	changed := gather_package_items(tree, list_items(tree, tree.nodes[root].slots[0]), project, diagnostics, &loaded, &items, {})
	if !changed do return root
	file := tree.nodes[root]
	file.slots[0] = add_list(tree, items[:])
	return add_node(tree, file)
}

@(private = "file")
gather_package_items :: proc(tree: ^Tree, source: []Node_Id, project: ^Project, diagnostics: ^[dynamic]Diagnostic, loaded: ^map[string]string, into: ^[dynamic]Node_Id, owner: Package_Declaration) -> (changed: bool) {
	for item in source {
		declaration := unwrap(tree, item)
		if declaration == 0 || tree.nodes[declaration].kind != .Import {
			append(into, item)
			if owner.name != 0 && declaration != 0 do append(&tree.packages, Package_Declaration{declaration, owner.name, owner.qualified})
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
		imported_as := import_name(tree, declaration)
		earlier, seen := loaded[path]
		// the import stays, for the name the package is used by: `strings` in `strings.contains`, `rl` in `rl.Color`
		if !seen {
			append(into, item)
			// an import inside a package is the package's business, not a line of the file to warn about
			if owner.name != 0 do append(&tree.packages, Package_Declaration{declaration, owner.name, owner.qualified})
		}
		if seen {
			// brought in already, by this file or by another package, and there is one copy of its declarations
			if earlier != imported_as {
				append(diagnostics, Diagnostic{
					code   = .Type_Error,
					start  = tree.nodes[declaration].start,
					end    = tree.nodes[declaration].end,
					detail = fmt.aprintf("`%s` is already imported as `%s`: a package has one name in a file", path, earlier, allocator = tree_allocator(tree)),
				})
			}
			continue
		}
		loaded[path] = imported_as
		// `core:` packages say what they are with a `name_` in front of each name instead of being tagged
		member_owner := Package_Declaration{name = intern(&tree.atoms, imported_as), qualified = Node_Id(tree.nodes[declaration].slots[0]) != 0}
		if strings.has_prefix(path, "core:") do member_owner = {}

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
				detail = fmt.aprintf("the package `%s` has an error (%s, line %d): %s", name, path_base(file), line, diagnostic_message(errors[0]), allocator = tree_allocator(tree)),
			})
			continue
		}
		// its nodes have no place in this file: they say they are at the import
		for index in first_node ..< len(tree.nodes) do tree.nodes[index].start, tree.nodes[index].end = tree.nodes[declaration].start, tree.nodes[declaration].end
		gather_package_items(tree, list_items(tree, tree.nodes[package_root].slots[0]), project, diagnostics, loaded, into, member_owner)
	}
	return
}
