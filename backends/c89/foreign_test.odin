#+build !js
package c89

import "core:strings"
import "core:testing"

import "../../lang"

// libc stands in for a C library: the declarations say what it has, the header comes from `#foreign`
FOREIGN_PROGRAM :: `package main
import "core:fmt"

#link("m")
#foreign("stdlib.h") abs :: proc(value: int) -> int {}
#foreign("string.h") strlen :: proc(text: cstring) -> int {}
#foreign("stdlib.h") div_t :: struct {
    quot: int,
    rem: int,
}
#foreign("stdlib.h") div :: proc(top: int, bottom: int) -> div_t {}
#foreign("stdlib.h", "labs") absolute :: proc(value: int) -> int {}

Point :: struct {
    x: int,
    y: int,
}

ORIGIN :: Point{3, 4}

main :: proc() {
    parts := div(7, 2)
    fmt.println(abs(-5), strlen("hello"), parts.quot, parts.rem, absolute(-9), ORIGIN.y)
}
`

generate_from_odin :: proc(t: ^testing.T, source: string) -> string {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), strings.clone(source, lang.tree_allocator(&tree)))
	testing.expect_value(t, len(diagnostics), 0)
	lang.check(&tree, root, &diagnostics)
	testing.expect_value(t, len(diagnostics), 0)
	output := generate(&tree, root, &diagnostics, context.temp_allocator)
	testing.expect_value(t, len(diagnostics), 0)
	return output
}

@(test)
test_foreign_declarations_come_from_the_header :: proc(t: ^testing.T) {
	c := generate_from_odin(t, FOREIGN_PROGRAM)
	// the headers are included, once each
	testing.expect_value(t, strings.count(c, "#include \"stdlib.h\""), 1)
	testing.expect(t, strings.contains(c, "#include \"string.h\""))
	// nothing is defined or declared for them: no prototype, no typedef, no renamed names
	testing.expect(t, !strings.contains(c, "static long abs("))
	testing.expect(t, !strings.contains(c, "typedef struct div_t"))
	testing.expect(t, strings.contains(c, "abs(-5L)"))
	testing.expect(t, strings.contains(c, "strlen(\"hello\")")) // a literal is a C string where one is asked for
	// the second argument of #foreign is the name C has
	testing.expect(t, strings.contains(c, "labs(-9L)"))
	// a struct of constants is an initializer, in field order
	testing.expect(t, strings.contains(c, "static const Point ORIGIN = {3L, 4L};"))
}

@(test)
test_foreign_program_builds_and_runs :: proc(t: ^testing.T) {
	c := generate_from_odin(t, FOREIGN_PROGRAM)
	// libc's headers are not strict C89 everywhere, so the test builds it the way `funC build` does
	output, _, exit_code, ok := compile_and_run(t, c, "foreign")
	if !ok do return
	testing.expect_value(t, exit_code, 0)
	testing.expect_value(t, strings.trim_space(output), "5 5 3 1 9 4")
}
