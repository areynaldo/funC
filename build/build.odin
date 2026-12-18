// Building programs: funC -> C89 -> a C compiler -> an executable. A program that calls C libraries
// says so itself (`#foreign` for what it calls, `#link` for what to link), and the project says where
// those libraries are (`include`, `libs`, `sources`, `flags`, `cc` in func.project).
package build

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

import "../lang"

// the libraries a program asks for with `#link("raylib")`, once each
linked_libraries :: proc(tree: ^lang.Tree, program: lang.Node_Id) -> []string {
	libraries := make([dynamic]string, context.temp_allocator)
	for item in lang.list_items(tree, tree.nodes[program].slots[0]) {
		for argument in lang.directive_arguments(tree, item, "link") {
			name := lang.atom_text(tree, tree.nodes[argument].atom)
			if !slice.contains(libraries[:], name) do append(&libraries, name)
		}
	}
	return libraries[:]
}

// whether the program calls into a C library, which decides how strictly its C is compiled
uses_c_libraries :: proc(tree: ^lang.Tree, program: lang.Node_Id) -> bool {
	for item in lang.list_items(tree, tree.nodes[program].slots[0]) {
		if len(lang.directive_arguments(tree, item, "foreign")) > 0 do return true
	}
	return false
}

// the C compiler and its first arguments: the project's `cc`, else the first of zig, gcc, clang, cc and tcc
find_compiler :: proc(project: ^lang.Project) -> (command: []string, found: bool) {
	if len(project.cc) > 0 {
		command = make([]string, len(project.cc), context.temp_allocator)
		for word, index in project.cc do command[index] = lang.expand_variables(word)
		if executable, ok := lang.find_executable(command[0]); ok do command[0] = executable
		return command, true
	}
	if zig, ok := lang.find_executable("zig"); ok {
		command = make([]string, 2, context.temp_allocator)
		command[0], command[1] = zig, "cc"
		return command, true
	}
	for name in ([]string{"gcc", "clang", "cc", "tcc"}) {
		if executable, ok := lang.find_executable(name); ok {
			command = make([]string, 1, context.temp_allocator)
			command[0] = executable
			return command, true
		}
	}
	return nil, false
}

// A library `name` is `libname.a` or `name.lib` in one of the project's folders, else the system's `-lname`
library_argument :: proc(project: ^lang.Project, name: string) -> string {
	for directory in project.lib_dirs {
		for file in ([]string{strings.concatenate({"lib", name, ".a"}, context.temp_allocator), strings.concatenate({name, ".lib"}, context.temp_allocator)}) {
			path, _ := filepath.join({lang.project_path(project, directory), file}, context.temp_allocator)
			if os.exists(path) do return path
		}
	}
	return strings.concatenate({"-l", name}, context.temp_allocator)
}

// The arguments that turn `c_file` into `executable`. A program that uses C libraries is compiled as
// GNU C99: their headers are not C89. One that doesn't stays strict C89
command_line :: proc(project: ^lang.Project, compiler: []string, c_file, executable: string, libraries: []string, with_c_libraries: bool) -> []string {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, ..compiler)
	if with_c_libraries do append(&command, "-std=gnu99", "-w")
	else do append(&command, "-std=c89", "-pedantic")
	for directory in project.include_dirs do append(&command, strings.concatenate({"-I", lang.project_path(project, directory)}, context.temp_allocator))
	append(&command, c_file)
	for source in project.sources do append(&command, lang.project_path(project, source))
	for library in libraries do append(&command, library_argument(project, library))
	append(&command, ..project.flags)
	append(&command, "-o", executable)
	return command[:]
}

// Compile `c_source` to `executable`. The messages are what the compiler printed; they are shown by the caller
compile :: proc(tree: ^lang.Tree, program: lang.Node_Id, c_source: string, project: ^lang.Project, executable: string) -> (ok: bool, messages: string) {
	compiler, found := find_compiler(project)
	if !found do return false, "no C compiler found: install zig, gcc, clang or tcc, or set `cc = ...` in func.project"

	directory := os.temp_dir(context.temp_allocator) or_else "."
	stem := filepath.stem(executable)
	c_file, _ := filepath.join({directory, fmt.tprintf("funC_%s.c", stem)}, context.temp_allocator)
	if err := os.write_entire_file_from_string(c_file, c_source); err != nil do return false, fmt.tprintf("can't write %s: %v", c_file, err)
	defer os.remove(c_file)

	command := command_line(project, compiler, c_file, executable, linked_libraries(tree, program), uses_c_libraries(tree, program))
	state, stdout, stderr, err := os.process_exec({command = command}, context.temp_allocator)
	if err != nil do return false, fmt.tprintf("can't start %s: %v", command[0], err)
	messages = strings.trim_space(strings.concatenate({string(stderr), string(stdout)}, context.temp_allocator))
	return state.success && state.exit_code == 0, messages
}

// run a program with this process's own input and output; its exit code
run :: proc(executable: string, arguments: []string = nil) -> (code: int, ok: bool) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, executable)
	append(&command, ..arguments)
	process, err := os.process_start({command = command[:], stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
	if err != nil do return 0, false
	state, wait_err := os.process_wait(process)
	return state.exit_code, wait_err == nil
}
