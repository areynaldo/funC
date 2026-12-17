// The browser build: no files, no environment, no programs to find. A project is the default one, and the
// only packages are the ones that come with funC.
#+build js
package lang

import "base:runtime"

long_lived_allocator :: proc "contextless" () -> runtime.Allocator {
	context = runtime.default_context()
	return runtime.default_wasm_allocator()
}

path_stem :: proc(path: string) -> string {
	end := len(path)
	for index := len(path) - 1; index >= 0; index -= 1 {
		if path[index] == '.' {end = index; break}
		if path[index] == '/' do break
	}
	start := 0
	for index := end - 1; index >= 0; index -= 1 do if path[index] == '/' {start = index + 1; break}
	return path[start:end]
}

path_base :: proc(path: string) -> string {
	for index := len(path) - 1; index >= 0; index -= 1 do if path[index] == '/' do return path[index + 1:]
	return path
}

read_package_directories :: proc(project: ^Project, name: string, allocator := context.temp_allocator) -> (text, file: string, found: bool) {
	return "", "", false
}

project_path :: proc(project: ^Project, path: string, allocator := context.temp_allocator) -> string {
	return path
}

expand_variables :: proc(text: string, allocator := context.temp_allocator) -> string {
	return text
}

find_project :: proc(start: string, allocator := context.allocator) -> (project: Project, path: string, found: bool) {
	return {}, "", false
}

find_executable :: proc(name: string, allocator := context.temp_allocator) -> (path: string, found: bool) {
	return "", false
}

load_syntax_directory :: proc(directory: string, report: proc(path: string, text: string, diagnostics: []Diagnostic)) {
}
