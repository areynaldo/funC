package meta

import "core:os"
import "core:strings"
import "core:testing"

import "../backends/c89"
import "../lang"

PROGRAM :: `package main
import "core:fmt"

LIMIT :: 4

helper :: proc(i: int) -> int {
    return i * 10
}

#meta table :: proc() {
    fmt.println("tens :: proc(i: int) -> int {")
    fmt.println("    switch i {")
    for i in 0..<LIMIT {
        fmt.println("    case", i, ":")
        fmt.println("        return", helper(i))
    }
    fmt.println("    }")
    fmt.println("    return 0")
    fmt.println("}")
}

main :: proc() {
    fmt.println(tens(3))
}
`

// the program parsed and expanded with `project`; the tree is the caller's to destroy
expand_program :: proc(tree: ^lang.Tree, source: string, project: ^lang.Project) -> (root: lang.Node_Id, diagnostics: [dynamic]lang.Diagnostic) {
	lang.tree_init(tree)
	text := strings.clone(source, lang.tree_allocator(tree))
	parsed, parse_errors := lang.parse(tree, lang.find_syntax("odin"), text)
	assert(len(parse_errors) == 0)
	root = expand(tree, parsed, project, &diagnostics)
	lang.check(tree, root, &diagnostics)
	return
}

// these need tcc, and say so when it isn't there rather than failing
tcc_available :: proc(project: ^lang.Project) -> bool {
	_, found := find_tcc(project)
	return found
}

@(test)
metaprogram_generates_declarations :: proc(t: ^testing.T) {
	project := lang.Project{meta = true}
	if !tcc_available(&project) do return
	tree: lang.Tree
	root, diagnostics := expand_program(&tree, PROGRAM, &project)
	defer lang.tree_destroy(&tree)
	defer delete(diagnostics)
	testing.expect_value(t, len(diagnostics), 0)
	// the generated procedure is in the program, the original file is not touched
	names := make([dynamic]string, context.temp_allocator)
	for item in lang.list_items(&tree, tree.nodes[root].slots[0]) do append(&names, lang.atom_text(&tree, tree.nodes[lang.unwrap(&tree, item)].atom))
	testing.expect(t, strings.contains(strings.join(names[:], " ", context.temp_allocator), "tens"))

	// the generated declaration is marked with where it came from
	expanded := lang.print_tree(&tree, lang.find_syntax("odin"), root, context.temp_allocator)
	testing.expect(t, strings.contains(expanded, "#generated(\"table\") tens :: proc"))

	// and it compiles, without the metaprogram
	c := c89.generate(&tree, root, &diagnostics, context.temp_allocator)
	testing.expect(t, strings.contains(c, "tens"))
	testing.expect(t, !strings.contains(c, "table"))
	testing.expect(t, strings.contains(c, "return 30L"))
}

@(test)
metaprograms_are_off_by_default :: proc(t: ^testing.T) {
	project := lang.Project{}
	tree: lang.Tree
	_, diagnostics := expand_program(&tree, PROGRAM, &project)
	defer lang.tree_destroy(&tree)
	defer delete(diagnostics)
	testing.expect(t, len(diagnostics) > 0)
	testing.expect(t, strings.contains(lang.diagnostic_message(diagnostics[0]), "metaprogram"))
}

@(test)
metaprogram_can_be_skipped_by_name :: proc(t: ^testing.T) {
	project := lang.Project{meta = true, meta_disabled = {"table"}}
	tree: lang.Tree
	_, diagnostics := expand_program(&tree, PROGRAM, &project)
	defer lang.tree_destroy(&tree)
	defer delete(diagnostics)
	// nothing ran, so what main calls isn't there
	testing.expect(t, len(diagnostics) > 0)
	testing.expect(t, strings.contains(lang.diagnostic_message(diagnostics[0]), "tens"))
}

@(test)
nonsense_output_is_a_diagnostic :: proc(t: ^testing.T) {
	project := lang.Project{meta = true}
	if !tcc_available(&project) do return
	tree: lang.Tree
	broken, _ := strings.replace(PROGRAM, "\"tens :: proc", "\"tens ::= {", 1, context.temp_allocator)
	_, diagnostics := expand_program(&tree, broken, &project)
	defer lang.tree_destroy(&tree)
	defer delete(diagnostics)
	testing.expect(t, len(diagnostics) > 0)
	testing.expect(t, strings.contains(lang.diagnostic_message(diagnostics[0]), "doesn't parse"))
}

@(test)
missing_tcc_is_reported :: proc(t: ^testing.T) {
	project := lang.Project{meta = true, tcc = "does/not/exist/tcc"}
	tree: lang.Tree
	_, diagnostics := expand_program(&tree, PROGRAM, &project)
	defer lang.tree_destroy(&tree)
	defer delete(diagnostics)
	testing.expect(t, len(diagnostics) > 0)
	testing.expect(t, strings.contains(lang.diagnostic_message(diagnostics[0]), "tcc was not found"))
}

@(test)
second_expansion_comes_from_the_cache :: proc(t: ^testing.T) {
	project := lang.Project{meta = true}
	if !tcc_available(&project) do return
	for _ in 0 ..< 2 {
		tree: lang.Tree
		_, diagnostics := expand_program(&tree, PROGRAM, &project)
		testing.expect_value(t, len(diagnostics), 0)
		delete(diagnostics)
		lang.tree_destroy(&tree)
	}
	testing.expect(t, len(cache) >= 1)
}
