#+build !js
package lang

import "core:os"
import "core:strings"
import "core:testing"

// the messages of checking a program in the Odin view
messages_of :: proc(source: string, project: ^Project = nil) -> []string {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root, diagnostics := parse(&tree, syntax("odin"), strings.clone(source, tree_allocator(&tree)))
	defer delete(diagnostics)
	if project != nil do root = resolve_packages(&tree, root, project, &diagnostics)
	check(&tree, root, &diagnostics)
	messages := make([]string, len(diagnostics), context.temp_allocator)
	for diagnostic, index in diagnostics do messages[index] = strings.clone(diagnostic_message(diagnostic), context.temp_allocator)
	return messages
}

@(test)
foreign_procedures_have_no_body :: proc(t: ^testing.T) {
	good := messages_of(`package main
#foreign("stdio.h") puts :: proc(text: cstring) -> int {}
main :: proc() {
    puts("hi")
}`)
	testing.expect_value(t, len(good), 0)

	bad := messages_of(`package main
#foreign("stdio.h") puts :: proc(text: cstring) -> int {
    return 1
}`)
	testing.expect_value(t, len(bad), 1)
	testing.expect(t, len(bad) == 1 && strings.contains(bad[0], "no body"))

	misplaced := messages_of(`package main
#foreign("x.h") count := 1`)
	testing.expect_value(t, len(misplaced), 1)
}

@(test)
cstring_is_not_string :: proc(t: ^testing.T) {
	// a literal is a cstring where one is asked for; a string value isn't
	messages := messages_of(`package main
#foreign("stdio.h") puts :: proc(text: cstring) -> int {}
main :: proc() {
    text := "a string"
    puts("fine")
    puts(text)
}`)
	testing.expect_value(t, len(messages), 1)
	testing.expect(t, len(messages) == 1 && messages[0] == "mismatched types")
}

@(test)
vendor_packages_come_in_as_declarations :: proc(t: ^testing.T) {
	project := Project{}
	messages := messages_of(`package main
import "vendor:raylib"

main :: proc() {
    InitWindow(100, 100, "hello")
    c := Color{1, 2, 3, 255}
    DrawRectangle(0, 0, 10, 10, RED)
    ClearBackground(c)
    CloseWindow()
}`, &project)
	testing.expect_value(t, len(messages), 0)

	// a package that doesn't exist is reported as one
	missing := messages_of(`package main
import "vendor:nothing_here"`, &project)
	testing.expect_value(t, len(missing), 1)
	testing.expect(t, len(missing) == 1 && strings.contains(missing[0], "nothing_here"))
}

@(test)
packages_are_found_in_project_folders :: proc(t: ^testing.T) {
	directory, _ := os.temp_directory(context.temp_allocator)
	path := strings.concatenate({directory, "/funC_test_pkg.fodin"}, context.temp_allocator)
	defer os.remove(path)
	testing.expect(t, os.write_entire_file(path, "package local\n\nanswer :: proc() -> int {\n    return 42\n}\n") == nil)
	project := Project{package_dirs = {directory}}
	messages := messages_of(`package main
import "x:funC_test_pkg"

main :: proc() {
    n := answer()
}`, &project)
	testing.expect_value(t, len(messages), 0)
}

@(test)
project_build_settings :: proc(t: ^testing.T) {
	project, diagnostics := parse_project("include = a, b\nlibs = lib\nsources = shim.c\ncc = zig cc\nflags = -O2 -lm\npackages = ./vendor\n", "", context.temp_allocator)
	testing.expect_value(t, len(diagnostics), 0)
	testing.expect_value(t, len(project.include_dirs), 2)
	testing.expect_value(t, project.sources[0], "shim.c")
	testing.expect_value(t, len(project.cc), 2)
	testing.expect_value(t, len(project.flags), 2)
	testing.expect_value(t, project.package_dirs[0], "./vendor")

	os.set_env("FUNC_TEST_VARIABLE", "/where")
	testing.expect_value(t, expand_variables("$FUNC_TEST_VARIABLE/include"), "/where/include")
	testing.expect_value(t, expand_variables("no variables"), "no variables")
	testing.expect_value(t, expand_variables("$FUNC_TEST_NOT_SET/x"), "/x")
}
