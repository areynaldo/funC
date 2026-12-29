#+build !js
package c89

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "../../lang"

// A package written in funC, used through an alias: its types, enum, constant and procedure are reached as `geo.Name`,
// and its own code says `Point` and `scale` without the alias.
GEOMETRY_PACKAGE :: `package geometry

Point :: struct {
    x: int,
    y: int,
}

Kind :: enum {Round, Square}

ORIGIN :: Point{0, 0}

scale :: proc(p: Point, by: int) -> Point {
    return Point{p.x * by, p.y * by}
}

double :: proc(p: Point) -> Point {
    return scale(p, 2)
}
`

ALIASED_PROGRAM :: `package main
import "core:fmt"
import geo "x:funC_geometry_test"

main :: proc() {
    p := geo.Point{3, 4}
    q := geo.double(p)
    kind := geo.Kind.Square
    corner: geo.Point = geo.ORIGIN
    fmt.println(q.x, q.y, corner.x, int(kind))
}
`

@(test)
test_aliased_package_builds_and_runs :: proc(t: ^testing.T) {
	directory, directory_error := os.temp_directory(context.temp_allocator)
	if directory_error != nil do return
	path := fmt.tprintf("%s/funC_geometry_test.fodin", directory)
	if os.write_entire_file(path, GEOMETRY_PACKAGE) != nil do return
	defer os.remove(path)

	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), strings.clone(ALIASED_PROGRAM, lang.tree_allocator(&tree)))
	project := lang.Project{package_dirs = {directory}}
	root = lang.resolve_packages(&tree, root, &project, &diagnostics)
	lang.check(&tree, root, &diagnostics)
	for diagnostic in diagnostics do testing.expectf(t, false, "%s", lang.diagnostic_message(diagnostic))
	if len(diagnostics) > 0 do return
	c := generate(&tree, root, &diagnostics, context.temp_allocator)
	testing.expect_value(t, len(diagnostics), 0)

	output, _, exit_code, ok := compile_and_run(t, c, "aliased")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, "6 8 0 1\n")
}
