// What needs the machine's files and environment: where a project is, which programs are installed, the
// folders of syntax files, a package's folder. The browser build has none of that (system_js.odin).
#+build !js
package lang

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strings"

// for what lives as long as the process: the syntaxes
long_lived_allocator :: proc "contextless" () -> runtime.Allocator {
	context = runtime.default_context()
	return runtime.heap_allocator()
}

path_stem :: proc(path: string) -> string {
	return filepath.stem(path)
}

path_base :: proc(path: string) -> string {
	return filepath.base(path)
}

// a package's text from one of the project's `packages` folders
read_package_directories :: proc(project: ^Project, name: string, allocator := context.temp_allocator) -> (text, file: string, found: bool) {
	for directory in project.package_dirs {
		for syntax in syntaxes {
			candidate, _ := filepath.join({project_path(project, directory), strings.concatenate({name, syntax.extension}, allocator)}, allocator)
			if data, err := os.read_entire_file_from_path(candidate, allocator); err == nil do return string(data), candidate, true
		}
	}
	return "", "", false
}

// a path from the project file: `$NAME` and a leading `~` are filled in, and a relative path is
// from the folder the file is in
project_path :: proc(project: ^Project, path: string, allocator := context.temp_allocator) -> string {
	path := expand_variables(path, allocator)
	if filepath.is_abs(path) || project.directory == "" do return path
	joined, _ := filepath.join({project.directory, path}, allocator)
	return joined
}

// `$RAYLIB/include` -> the value of RAYLIB, then `/include`; `~/x` -> the home folder. An unset one is empty
expand_variables :: proc(text: string, allocator := context.temp_allocator) -> string {
	if !strings.contains_any(text, "$~") do return text
	builder := strings.builder_make(allocator)
	for index := 0; index < len(text); index += 1 {
		switch {
		case text[index] == '~' && index == 0 && (len(text) == 1 || text[1] == '/' || text[1] == '\\'):
			home, _ := os.lookup_env(ODIN_OS == .Windows ? "USERPROFILE" : "HOME", allocator)
			strings.write_string(&builder, home)
		case text[index] == '$':
			end := index + 1
			for end < len(text) && is_word(text[end]) do end += 1
			value, _ := os.lookup_env(text[index + 1:end], allocator)
			strings.write_string(&builder, value)
			index = end - 1
		case:
			strings.write_byte(&builder, text[index])
		}
	}
	return strings.to_string(builder)
}

// the nearest func.project in `start` (a folder or a file) or a folder above it.
// `path` is where it was found; a project with no file is the default one (everything on, metaprograms off)
find_project :: proc(start: string, allocator := context.allocator) -> (project: Project, path: string, found: bool) {
	scratch := scratch_begin()
	defer scratch_end(scratch)
	directory, _ := filepath.abs(start, scratch.allocator)
	if os.is_file(directory) do directory = filepath.dir(directory)
	for {
		candidate, _ := filepath.join({directory, PROJECT_FILE}, scratch.allocator)
		if data, err := os.read_entire_file_from_path(candidate, scratch.allocator); err == nil {
			project, _ = parse_project(string(data), directory, allocator)
			return project, strings.clone(candidate, allocator), true
		}
		parent := filepath.dir(directory)
		if parent == directory || parent == "" do return {}, "", false
		directory = parent
	}
}

// an executable on PATH: `zig` -> C:\Program Files\zig\zig.exe
find_executable :: proc(name: string, allocator := context.temp_allocator) -> (path: string, found: bool) {
	extension, separator := "", ":"
	when ODIN_OS == .Windows {
		extension, separator = ".exe", ";"
	}
	search := os.lookup_env("PATH", allocator) or_return
	for directory in strings.split(search, separator, allocator) {
		if directory == "" do continue
		candidate, _ := filepath.join({directory, strings.concatenate({name, extension}, allocator)}, allocator)
		if os.exists(candidate) do return candidate, true
	}
	return "", false
}

// load every .syntax file in a directory; files with errors are skipped and reported.
// What `report` gets is only valid during the call
load_syntax_directory :: proc(directory: string, report: proc(path: string, text: string, diagnostics: []Diagnostic)) {
	scratch := scratch_begin()
	defer scratch_end(scratch)
	files, err := os.read_all_directory_by_path(directory, scratch.allocator)
	if err != nil do return
	// a syntax that extends another comes after the ones that stand alone
	for pass in 0 ..< 2 {
		for file in files {
			if !strings.has_suffix(file.name, ".syntax") do continue
			data, read_err := os.read_entire_file_from_path(file.fullpath, scratch.allocator)
			if read_err != nil do continue
			_, _, _, extends := find_extends(string(data))
			if int(extends) != pass do continue
			// the diagnostics are reported below, after loading has given back its scratch space: they can't live in it
			syntax, diagnostics := new_syntax(string(data), context.temp_allocator)
			if syntax != nil do register_syntax(syntax)
			else if report != nil do report(file.fullpath, string(data), diagnostics[:])
		}
	}
}
