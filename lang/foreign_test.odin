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

@(test)
bindings_check_with_their_handles_and_constants :: proc(t: ^testing.T) {
	project := Project{}
	sdl := messages_of(`package main
import "vendor:sdl3"

main :: proc() {
    SDL_Init(SDL_INIT_VIDEO)
    window := SDL_CreateWindow("hello", 640, 360, SDL_WINDOW_OPENGL | SDL_WINDOW_RESIZABLE)
    renderer := SDL_CreateRenderer(window, nil)
    gl_context := SDL_GL_CreateContext(window)
    if gl_context == nil {
        return
    }
    event: SDL_Event
    for SDL_PollEvent(&event) {
        if event.type == SDL_EVENT_KEY_DOWN && event.key.key == SDLK_ESCAPE {
            return
        }
    }
    SDL_GL_DestroyContext(gl_context)
}`, &project)
	testing.expect_value(t, len(sdl), 0)

	others := messages_of(`package main
import "vendor:vulkan"
import "vendor:opengl"
import "vendor:win32"

main :: proc() {
    application := VkApplicationInfo{VK_STRUCTURE_TYPE_APPLICATION_INFO, nil, "funC", 1, "none", 1, VK_API_VERSION_1_3}
    create := VkInstanceCreateInfo{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, nil, 0, &application, 0, nil, 0, nil}
    instance: VkInstance
    if vkCreateInstance(&create, nil, &instance) != VK_SUCCESS {
        return
    }
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT)
    MessageBoxA(nil, "hi", "funC", MB_OK | MB_ICONINFORMATION)
}`, &project)
	testing.expect_value(t, len(others), 0)

	// a handle takes nil and its own kind, not a number
	wrong := messages_of(`package main
import "vendor:win32"

main :: proc() {
    handle: HWND = 5
}`, &project)
	testing.expect_value(t, len(wrong), 1)
}

@(test)
hexadecimal_numbers_keep_their_spelling :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	source := "package main\n\nMASK :: 0xFF\n\nmain :: proc() {\n    flags := 0x20 | 0x10\n}\n"
	root, diagnostics := parse(&tree, syntax("odin"), strings.clone(source, tree_allocator(&tree)))
	defer delete(diagnostics)
	testing.expect_value(t, len(diagnostics), 0)
	check(&tree, root, &diagnostics)
	testing.expect_value(t, len(diagnostics), 0)
	for view in ([]string{"odin", "rust", "lua", "python", "go", "func"}) {
		printed := print_tree(&tree, syntax(view), root, context.temp_allocator)
		testing.expect(t, strings.contains(printed, "0xFF") && strings.contains(printed, "0x20"), view)
	}
	_, ok := parse_integer("0x4000004f")
	testing.expect(t, ok)
}

// a `#c_vararg` procedure takes values C can pass in its `...`, and nothing else
@(test)
c_vararg_takes_extra_arguments_of_c_types :: proc(t: ^testing.T) {
	good := messages_of(`package main
#foreign("stdio.h") #c_vararg printf :: proc(format: cstring) -> i32 {}
main :: proc() {
    printf("none")
    printf("%d %f %s", 7, 1.5, "text")
}`)
	testing.expect_value(t, len(good), 0)

	either_order := messages_of(`package main
#c_vararg #foreign("stdio.h") printf :: proc(format: cstring) -> i32 {}
main :: proc() {
    printf("%d", 1)
}`)
	testing.expect_value(t, len(either_order), 0)

	bad := messages_of(`package main
#foreign("stdio.h") #c_vararg printf :: proc(format: cstring) -> i32 {}
#c_vararg local :: proc(format: cstring) {}
main :: proc() {
    text := "a string"
    printf()
    printf("%s", text)
}`)
	testing.expect_value(t, len(bad), 3)
	if len(bad) == 3 {
		testing.expect(t, strings.contains(bad[0], "goes with `#foreign`"), bad[0])
		testing.expect(t, strings.contains(bad[1], "takes at least 1 argument"), bad[1])
		testing.expect(t, strings.contains(bad[2], "C can't take"), bad[2])
	}
}

@(test)
import_aliases_keep_a_package_behind_its_name :: proc(t: ^testing.T) {
	project := Project{}
	// everything of the package is reached through the alias: procedures, constants and types, as a value or in a type
	good := messages_of(`package main
import rl "vendor:raylib"

main :: proc() {
    rl.InitWindow(100, 100, "hello")
    c: rl.Color = rl.Color{1, 2, 3, 255}
    rl.DrawRectangle(0, 0, 10, 10, rl.RED)
    rl.ClearBackground(c)
    colors := make([]rl.Color, 4)
    rl.CloseWindow()
}`, &project)
	testing.expect_value(t, len(good), 0)

	// the plain names are not in the file's scope any more
	bare := messages_of(`package main
import rl "vendor:raylib"

main :: proc() {
    InitWindow(100, 100, "hello")
}`, &project)
	testing.expect_value(t, len(bare), 1)
	testing.expect(t, len(bare) == 1 && strings.contains(bare[0], "`InitWindow` is not defined"))

	// ... so the file can have a `Color` of its own next to raylib's
	own := messages_of(`package main
import rl "vendor:raylib"

Vector2 :: struct {x: f32, y: f32}

main :: proc() {
    own := Vector2{1, 2}
    theirs := rl.Vector2{1, 2}
}`, &project)
	testing.expect(t, len(own) > 0 && strings.contains(own[0], "already defined"), "C has one namespace")

	// a name the package doesn't have is reported with the package
	missing := messages_of(`package main
import rl "vendor:raylib"

main :: proc() {
    rl.InitWindo(100, 100, "hello")
    x: rl.Colour
}`, &project)
	testing.expect_value(t, len(missing), 2)
	testing.expect(t, len(missing) == 2 && strings.contains(missing[0], "package `rl` has no `InitWindo`"))

	// a package has one name in a file
	twice := messages_of(`package main
import rl "vendor:raylib"
import r "vendor:raylib"
`, &project)
	testing.expect_value(t, len(twice), 1)
}

@(test)
imports_without_an_alias_still_come_in_flat :: proc(t: ^testing.T) {
	project := Project{}
	// no alias: the names are in scope as they always were, and the package's name reaches them too
	messages := messages_of(`package main
import "vendor:raylib"

main :: proc() {
    InitWindow(100, 100, "hello")
    raylib.CloseWindow()
    c := raylib.Color{1, 2, 3, 255}
}`, &project)
	testing.expect_value(t, len(messages), 0)
}
