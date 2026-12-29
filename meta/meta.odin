// Metaprograms: `#meta` procedures that run when a program is built and print more declarations.
//
//     #meta squares :: proc() {
//         fmt.println("SQUARES :: [4]int{0, 1, 4, 9}")
//     }
//
// A metaprogram is ordinary funC. To run one, this package takes the declarations it uses (the
// imports, and whatever constants, types and procedures it refers to, transitively), makes the
// metaprogram their `main`, compiles that with the C89 backend and runs the C with tcc. What it
// prints is parsed as Odin-view declarations and added to the file: the checker and the backends
// see them next to the ones the user wrote, and the views never show them.
//
//     funC text --parse--> tree --meta--> tree + generated declarations --check--> c89
//                            \-- c89 + tcc -run: prints declarations --/
//
// Running native code is a decision the project makes (`meta = on` in func.project), never one an
// editor makes by opening a file. Results are kept by the hash of the C that was run, so a
// metaprogram that hasn't changed isn't run again.
package meta

import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "base:runtime"

import "../backends/c89"
import "../lang"

// the C of a metaprogram and tcc's path -> what it printed. Lives as long as the process, on the heap
// (and behind a lock: a server may expand documents from more than one thread)
cache: map[u64]string
cache_lock: sync.Mutex

// Expand the program: bring in the packages it imports (`import "vendor:raylib"`), add what the file's metaprograms print, then expand its `#macro` calls (which
// needs no compiler). Returns the file to check and compile: `root` itself when there is nothing to
// expand, otherwise a new File with the same declarations and then the generated ones.
// Problems (a metaprogram that doesn't compile, doesn't run or prints nonsense) are diagnostics at the
// `#meta` declaration. The original tree and file are never changed: views still print what was written
expand :: proc(tree: ^lang.Tree, file: lang.Node_Id, project: ^lang.Project, diagnostics: ^[dynamic]lang.Diagnostic) -> lang.Node_Id {
	if file == 0 do return file
	// packages written in funC come first: they may bring metaprograms and macros of their own
	root := lang.resolve_packages(tree, file, project, diagnostics)
	items := lang.list_items(tree, tree.nodes[root].slots[0])
	programs := make([dynamic]lang.Node_Id, context.temp_allocator)
	for item in items do if lang.has_directive(tree, item, "meta") do append(&programs, item)
	if len(programs) == 0 do return lang.expand_macros(tree, root, diagnostics)

	generated := make([dynamic]lang.Node_Id, context.temp_allocator)
	for item in programs {
		name := lang.atom_text(tree, tree.nodes[lang.unwrap(tree, item)].atom)
		if !project.meta {
			problem(tree, diagnostics, item, "`%s` is a metaprogram, and they are off: set `meta = on` in %s", name, lang.PROJECT_FILE)
			continue
		}
		if skipped(project, name) do continue
		output, ok := run(tree, items, item, project, diagnostics)
		if ok do parse_output(tree, item, output, &generated, diagnostics)
	}

	all := make([dynamic]lang.Node_Id, 0, len(items) + len(generated), context.temp_allocator)
	append(&all, ..items)
	append(&all, ..generated[:])
	file := tree.nodes[root]
	file.slots[0] = lang.add_list(tree, all[:])
	return lang.expand_macros(tree, lang.add_node(tree, file), diagnostics)
}

skipped :: proc(project: ^lang.Project, name: string) -> bool {
	for skipped in project.meta_disabled do if skipped == name do return true
	return false
}

// a diagnostic at a declaration, kept as long as the tree
problem :: proc(tree: ^lang.Tree, diagnostics: ^[dynamic]lang.Diagnostic, at: lang.Node_Id, format: string, args: ..any) {
	node := tree.nodes[at]
	append(diagnostics, lang.Diagnostic {
		code   = .Type_Error,
		start  = node.start,
		end    = node.end,
		detail = fmt.aprintf(format, ..args, allocator = lang.tree_allocator(tree)),
	})
}

// ---- what a metaprogram needs ----

// every name a subtree mentions: identifiers and the types it names
collect_names :: proc(tree: ^lang.Tree, node: lang.Node_Id, names: ^map[string]bool) {
	if node == 0 do return
	data := tree.nodes[node]
	if data.kind == .Identifier || data.kind == .Type do names[lang.atom_text(tree, data.atom)] = true
	for field in lang.FIELDS[data.kind] {
		switch field.kind {
		case .Atom:
		case .Child: collect_names(tree, lang.Node_Id(data.slots[field.slot]), names)
		case .List:  for child in lang.list_items(tree, data.slots[field.slot]) do collect_names(tree, child, names)
		}
	}
}

// The file for a metaprogram: the imports, the declarations it needs (in the order they were written),
// and the metaprogram itself under the name `main`. Other metaprograms and the real `main` are never
// needed: they don't exist yet, as far as this one is concerned
program_for :: proc(tree: ^lang.Tree, items: []lang.Node_Id, meta: lang.Node_Id) -> lang.Node_Id {
	declared := make(map[string]lang.Node_Id, context.temp_allocator)
	for item in items {
		declaration := lang.unwrap(tree, item)
		if declaration == 0 || lang.has_directive(tree, item, "meta") do continue
		name := lang.atom_text(tree, tree.nodes[declaration].atom)
		if name != "" && name != "main" do declared[name] = item
	}
	needed := make(map[lang.Node_Id]bool, context.temp_allocator)
	pending := make([dynamic]lang.Node_Id, context.temp_allocator)
	append(&pending, meta)
	for len(pending) > 0 {
		names := make(map[string]bool, context.temp_allocator)
		collect_names(tree, pop(&pending), &names)
		for name in names do if item, found := declared[name]; found && !needed[item] {
			needed[item] = true
			append(&pending, item)
		}
	}
	chosen := make([dynamic]lang.Node_Id, context.temp_allocator)
	for item in items {
		declaration := lang.unwrap(tree, item)
		if declaration != 0 && (is_kept_import(tree, declaration) || needed[item]) && !lang.has_directive(tree, item, "meta") {
			append(&chosen, item)
		}
	}
	main := tree.nodes[lang.unwrap(tree, meta)]
	main.atom = lang.intern(&tree.atoms, "main")
	append(&chosen, lang.add_node(tree, main))
	return lang.add_node(tree, lang.Node{kind = .File, atom = tree.nodes[lang.unwrap(tree, meta)].atom, slots = {u32(lang.add_list(tree, chosen[:])), 0, 0}})
}

// A package that is part of the compiler (`core:fmt`) or used by its prefixed names (`core:strings`) stays an import. One
// written in funC and brought in by resolve_packages (`vendor:raylib`) is already in the items as declarations, and
// what the metaprogram needs of them comes with it: the import would only be looked for again
is_kept_import :: proc(tree: ^lang.Tree, declaration: lang.Node_Id) -> bool {
	if tree.nodes[declaration].kind != .Import do return false
	path := lang.atom_text(tree, tree.nodes[declaration].atom)
	return lang.find_package(path) != nil || strings.has_prefix(path, "core:")
}

// ---- running ----

// Compile and run one metaprogram; what it printed. False when it couldn't be run, with the
// reason in the diagnostics
run :: proc(tree: ^lang.Tree, items: []lang.Node_Id, meta: lang.Node_Id, project: ^lang.Project, diagnostics: ^[dynamic]lang.Diagnostic) -> (output: string, ok: bool) {
	name := lang.atom_text(tree, tree.nodes[lang.unwrap(tree, meta)].atom)
	// the program goes through the tree form and back, into a tree of its own: checking it must not
	// leave anything behind in the document's
	text := lang.print_tree(tree, lang.find_syntax("func"), program_for(tree, items, meta), context.temp_allocator)
	program: lang.Tree
	lang.tree_init(&program)
	defer lang.tree_destroy(&program)
	source := strings.clone(text, lang.tree_allocator(&program))
	root, parse_errors := lang.parse(&program, lang.find_syntax("func"), source)
	if len(parse_errors) > 0 {
		problem(tree, diagnostics, meta, "the metaprogram `%s` could not be built: %s", name, lang.diagnostic_message(parse_errors[0]))
		return "", false
	}
	errors: [dynamic]lang.Diagnostic
	root = lang.expand_macros(&program, root, &errors)
	lang.check(&program, root, &errors)
	c_source: string
	if len(errors) == 0 do c_source = c89.generate(&program, root, &errors, context.temp_allocator)
	if len(errors) > 0 {
		problem(tree, diagnostics, meta, "the metaprogram `%s` has an error: %s", name, lang.diagnostic_message(errors[0]))
		return "", false
	}
	return execute(tree, c_source, meta, name, project, diagnostics)
}

// run the C with tcc, or take what the same C printed last time
execute :: proc(tree: ^lang.Tree, c_source: string, meta: lang.Node_Id, name: string, project: ^lang.Project, diagnostics: ^[dynamic]lang.Diagnostic) -> (output: string, ok: bool) {
	compiler, found := find_tcc(project)
	if !found {
		problem(tree, diagnostics, meta, "can't run `%s`: tcc was not found. Put it on PATH, or set `tcc = <path>` in %s", name, lang.PROJECT_FILE)
		return "", false
	}
	key := hash.fnv64a(transmute([]u8)c_source) ~ hash.fnv64a(transmute([]u8)compiler)
	{
		sync.guard(&cache_lock)
		if cached, hit := cache[key]; hit do return cached, true
	}

	directory := os.temp_dir(context.temp_allocator) or_else "."
	path, _ := filepath.join({directory, fmt.tprintf("funC_meta_%016x.c", key)}, context.temp_allocator)
	if err := os.write_entire_file_from_string(path, c_source); err != nil {
		problem(tree, diagnostics, meta, "can't run `%s`: writing %s failed: %v", name, path, err)
		return "", false
	}
	defer os.remove(path)

	state, stdout, stderr, err := os.process_exec({command = {compiler, "-run", path}}, context.temp_allocator)
	if err != nil {
		problem(tree, diagnostics, meta, "can't run `%s`: starting tcc failed: %v", name, err)
		return "", false
	}
	if !state.success {
		message := strings.trim_space(string(stderr))
		if len(message) > 400 do message = message[:400]
		problem(tree, diagnostics, meta, "the metaprogram `%s` failed (exit code %d)%s%s", name, state.exit_code, message == "" ? "" : ": ", message)
		return "", false
	}
	sync.guard(&cache_lock)
	output = strings.clone(string(stdout), runtime.heap_allocator())
	if cache == nil do cache = make(map[u64]string, runtime.heap_allocator())
	cache[key] = output
	return output, true
}

// tcc: the project's setting, FUNC_TCC, PATH, and where scoop puts it
find_tcc :: proc(project: ^lang.Project) -> (path: string, found: bool) {
	if project.tcc != "" {
		path = lang.project_path(project, project.tcc)
		return path, os.exists(path)
	}
	if path, found = os.lookup_env("FUNC_TCC", context.temp_allocator); found && os.exists(path) do return path, true
	when ODIN_OS == .Windows {
		executable, separator := "tcc.exe", ";"
	} else {
		executable, separator := "tcc", ":"
	}
	if search, has_path := os.lookup_env("PATH", context.temp_allocator); has_path {
		for directory in strings.split(search, separator, context.temp_allocator) {
			candidate, _ := filepath.join({directory, executable}, context.temp_allocator)
			if directory != "" && os.exists(candidate) do return candidate, true
		}
	}
	when ODIN_OS == .Windows {
		if home, has_home := os.lookup_env("USERPROFILE", context.temp_allocator); has_home {
			candidate, _ := filepath.join({home, "scoop", "apps", "tcc", "current", "tcc", "tcc.exe"}, context.temp_allocator)
			if os.exists(candidate) do return candidate, true
		}
	}
	return "", false
}

// ---- what comes back ----

// Parse what a metaprogram printed (declarations, in the Odin view) and add them to `generated`.
// Their nodes remember `meta`'s place in the file, since they have none of their own, and the
// tokens the parse recorded go: they belong to the text of the output, not of the document
parse_output :: proc(tree: ^lang.Tree, meta: lang.Node_Id, output: string, generated: ^[dynamic]lang.Node_Id, diagnostics: ^[dynamic]lang.Diagnostic) {
	name := lang.atom_text(tree, tree.nodes[lang.unwrap(tree, meta)].atom)
	// a file in the Odin view starts with its package line
	source := strings.concatenate({"package generated\n\n", output}, lang.tree_allocator(tree))
	first_node, tokens := len(tree.nodes), len(tree.tokens)
	file, errors := lang.parse(tree, lang.find_syntax("odin"), source)
	resize(&tree.tokens, tokens)
	if len(errors) > 0 {
		line, _ := lang.line_column(source, errors[0].start)
		problem(tree, diagnostics, meta, "`%s` printed code that doesn't parse (line %d of its output): %s", name, line - 2, lang.diagnostic_message(errors[0]))
		return
	}
	start, end := tree.nodes[meta].start, tree.nodes[meta].end
	for index in first_node ..< len(tree.nodes) do tree.nodes[index].start, tree.nodes[index].end = start, end
	// each declaration goes in as `#generated("name") declaration`, so every view of the
	// expanded program says where it came from
	origin := lang.add_node(tree, lang.Node{kind = .StringLiteral, atom = lang.intern(&tree.atoms, name), start = start, end = end})
	arguments := lang.add_list(tree, {origin})
	for item in lang.list_items(tree, tree.nodes[file].slots[0]) {
		tag := lang.Node{kind = .Directive, atom = lang.intern(&tree.atoms, "generated"), start = start, end = end}
		tag.slots[0], tag.slots[1] = arguments, u32(item)
		append(generated, lang.add_node(tree, tag))
	}
}
