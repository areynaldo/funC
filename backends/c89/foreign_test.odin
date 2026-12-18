#+build !js
package c89

import "core:strings"
import "core:testing"

import "../../lang"

// libc stands in for a C library: the declarations say what it has, the header comes from `#foreign`
FOREIGN_PROGRAM :: `package main
import "core:fmt"

#link("m")
#foreign("stdlib.h") abs :: proc(value: i32) -> i32 {}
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
	testing.expect(t, strings.contains(c, "abs(-5)"))
	testing.expect(t, strings.contains(c, "strlen(\"hello\")")) // a literal is a C string where one is asked for
	// the second argument of #foreign is the name C has
	testing.expect(t, strings.contains(c, "labs(-9)"))
	// a struct of constants is an initializer, in field order
	testing.expect(t, strings.contains(c, "static const Point ORIGIN = {3, 4};"))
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

// a handle is written by the name its header gives it, so `&handle` is `Handle *`, not `void **`; `rawptr` is `void *`
@(test)
test_foreign_handles_and_raw_pointers :: proc(t: ^testing.T) {
	output := generate_from_odin(t, `package main
#foreign("lib.h") Handle :: distinct rawptr
#foreign("lib.h") open :: proc(out: ^Handle, data: rawptr) -> i32 {}

main :: proc() {
    handle: Handle
    if open(&handle, nil) != 0 {
        return
    }
    if handle == nil {
        return
    }
    mask := 0x20 | 0x10
}
`)
	testing.expect(t, strings.contains(output, "Handle handle"), output)
	testing.expect(t, strings.contains(output, "open((&handle), 0)"), output)
	testing.expect(t, !strings.contains(output, "void **"), output)
}

@(test)
test_tests_are_left_out_unless_asked_for :: proc(t: ^testing.T) {
	source := `package main
double :: proc(n: int) -> int {
    return n * 2
}

#test doubles :: proc() {
    expect(double(2) == 4)
    expect_equal(double(3), 6)
}

main :: proc() {
}
`
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), strings.clone(source, lang.tree_allocator(&tree)))
	lang.check(&tree, root, &diagnostics)
	testing.expect_value(t, len(diagnostics), 0)
	program := generate(&tree, root, &diagnostics, context.temp_allocator)
	testing.expect(t, !strings.contains(program, "doubles"), program)
	tests := generate(&tree, root, &diagnostics, context.temp_allocator, testing = true)
	testing.expect(t, strings.contains(tests, "doubles()"), tests)
	testing.expect(t, strings.contains(tests, "double(3) == 6"), tests)
	testing.expect_value(t, len(diagnostics), 0)
}

@(test)
test_several_results_become_a_struct :: proc(t: ^testing.T) {
	output := generate_from_odin(t, `package main
import "core:fmt"

divide :: proc(a: int, b: int) -> (int, bool) {
    if b == 0 {
        return 0, false
    }
    return a / b, true
}

main :: proc() {
    q, ok := divide(10, 2)
    _, bad := divide(1, 0)
    q, ok = divide(8, 4)
    fmt.println(q, ok, bad)
}
`)
	testing.expect(t, strings.contains(output, "Tuple_i32_bool"), output)
	testing.expect(t, strings.contains(output, "funC_make_Tuple_i32_bool"), output)
	testing.expect(t, strings.contains(output, "funC_results.f1"), output)
}

@(test)
test_procedure_literals_are_static_functions :: proc(t: ^testing.T) {
	output := generate_from_odin(t, `package main
#foreign("stdlib.h") qsort :: proc(base: rawptr, count: u64, size: u64, compare: proc(rawptr, rawptr) -> i32) {}

main :: proc() {
    numbers := [2]i32{2, 1}
    qsort(&numbers, 2, 4, proc(a: rawptr, b: rawptr) -> i32 {
        return cast(^i32, a)^ - cast(^i32, b)^
    })
}
`)
	testing.expect(t, strings.contains(output, "static funC_i32 funC_literal_0("), output)
	testing.expect(t, strings.contains(output, "((void *)funC_literal_0)"), output)
}

// the arguments after the named ones go to C as they are written
@(test)
test_c_vararg_calls_pass_every_argument :: proc(t: ^testing.T) {
	c := generate_from_odin(t, `package main
#foreign("stdio.h") #c_vararg printf :: proc(format: cstring) -> i32 {}
main :: proc() {
    printf("%d %d %s\n", 7, 8, "text")
}`)
	output, _, exit_code, ok := compile_and_run(t, c, "c_vararg")
	if !ok do return
	testing.expect_value(t, exit_code, 0)
	testing.expect_value(t, strings.trim_space(output), "7 8 text")
}
