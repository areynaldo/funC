// Project configuration: a `func.project` file next to the code, found by walking up from a file.
// It is part of the core library so the command line and the language server read it the same way.
//
//     # which views the editor offers (the core views, listed below, can't be turned off)
//     views = rust, lua, python, go, odin       # only these; leave out to offer every view
//     disable = haskell                         # or: everything except these
//     syntaxes = ./views                        # directories of extra .syntax files
//
//     # metaprograms (`#meta` procedures) run native code at build time: off until the project says so
//     meta = on
//     meta.disable = tables, getters            # skip these by name, e.g. while debugging one
//     tcc = C:/tools/tcc/tcc.exe                # the compiler that runs them; found on PATH if left out
//
//     # programs that use C libraries (`funC build`, `funC run`)
//     packages = ./bindings                     # where `import "vendor:name"` looks for name.fodin (or any view's extension)
//     include = $RAYLIB/include                 # C header folders
//     libs = $RAYLIB/lib                        # folders with the libraries `#link("name")` asks for
//     sources = shim.c                          # more C files to build with the program
//     cc = zig cc                               # the C compiler; zig, gcc, clang or tcc, whichever is found, if left out
//     flags = -O2                               # more compiler flags
//
// One `key = value` per line; values are separated by commas or spaces, `#` starts a comment.
// Relative paths are from the folder the file is in; `$NAME` is an environment variable, `~` the home folder.
package lang

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

PROJECT_FILE :: "func.project"

// the views every project keeps: they are how the language is meant to be read and taught
CORE_VIEWS :: [?]string{"rust", "lua", "python", "go", "odin", "func"}

Project :: struct {
	directory:     string, // where the file is; "" for the default project
	views:         []string, // when not empty, the only views offered (plus the core ones)
	disabled:      []string,
	syntax_dirs:   []string, // absolute, or relative to the folder the process runs in
	meta:          bool, // may metaprograms run?
	meta_disabled: []string, // names of `#meta` procedures to skip
	tcc:           string,
	// building programs that call C
	package_dirs:  []string, // where `import "vendor:name"` finds name's bindings, before the ones built in
	include_dirs:  []string,
	lib_dirs:      []string,
	sources:       []string, // extra C files
	cc:            []string, // the C compiler and its first arguments (`zig cc`); empty: look for one
	flags:         []string,
}

// Parse the text of a project file. Everything allocated (the lists, the messages) uses `allocator`;
// the strings are copies, so the text can go. Errors are Invalid_Syntax diagnostics
parse_project :: proc(text, directory: string, allocator := context.allocator) -> (project: Project, diagnostics: [dynamic]Diagnostic) {
	diagnostics = make([dynamic]Diagnostic, allocator)
	disable_start, disable_end := 0, 0 // the `disable` line, for errors about what it lists
	project.directory = strings.clone(directory, allocator)
	error :: proc(diagnostics: ^[dynamic]Diagnostic, start, end: int, allocator: runtime.Allocator, format: string, args: ..any) {
		append(diagnostics, Diagnostic{code = .Invalid_Syntax, start = u32(start), end = u32(end), detail = fmt.aprintf(format, ..args, allocator = allocator)})
	}
	// a list of words, separated by commas or spaces
	words :: proc(value: string, allocator: runtime.Allocator) -> []string {
		result := make([dynamic]string, allocator)
		for word in strings.split_multi(value, {",", " ", "\t"}, context.temp_allocator) {
			if word != "" do append(&result, strings.clone(word, allocator))
		}
		return result[:]
	}

	for line_start := 0; line_start < len(text); {
		line_end := strings.index_byte(text[line_start:], '\n')
		line_end = line_end < 0 ? len(text) : line_start + line_end
		line := strings.trim_right(text[line_start:line_end], "\r")
		defer line_start = line_end + 1

		if hash := strings.index_byte(line, '#'); hash >= 0 do line = line[:hash]
		if strings.trim_space(line) == "" do continue
		equals := strings.index_byte(line, '=')
		if equals < 0 {
			error(&diagnostics, line_start, line_start + len(line), allocator, "expected `setting = value`")
			continue
		}
		key, value := strings.trim_space(line[:equals]), strings.trim_space(line[equals + 1:])
		switch key {
		case "views":         project.views = words(value, allocator)
		case "disable":       project.disabled = words(value, allocator); disable_start, disable_end = line_start, line_start + len(line)
		case "syntaxes":      project.syntax_dirs = words(value, allocator)
		case "meta.disable":  project.meta_disabled = words(value, allocator)
		case "tcc":           project.tcc = strings.clone(value, allocator)
		case "packages":      project.package_dirs = words(value, allocator)
		case "include":       project.include_dirs = words(value, allocator)
		case "libs":          project.lib_dirs = words(value, allocator)
		case "sources":       project.sources = words(value, allocator)
		case "cc":            project.cc = words(value, allocator)
		case "flags":         project.flags = words(value, allocator)
		case "meta":
			switch value {
			case "on", "true", "yes":  project.meta = true
			case "off", "false", "no": project.meta = false
			case: error(&diagnostics, line_start, line_start + len(line), allocator, "`meta` is `on` or `off`, not `%s`", value)
			}
		case:
			error(&diagnostics, line_start, line_start + len(line), allocator, "unknown setting `%s`: expected views, disable, syntaxes, meta, meta.disable, tcc, packages, include, libs, sources, cc or flags", key)
		}
	}
	for name in project.disabled do for core in CORE_VIEWS {
		if name == core do error(&diagnostics, disable_start, disable_end, allocator, "the `%s` view is one of the core views and can't be disabled", core)
	}
	return
}

// whether a view is offered in this project. The core views always are
view_enabled :: proc(project: ^Project, name: string) -> bool {
	for core in CORE_VIEWS do if name == core do return true
	for disabled in project.disabled do if name == disabled do return false
	if len(project.views) == 0 do return true
	for view in project.views do if name == view do return true
	return false
}

// the syntaxes a project offers, in registry order
enabled_syntaxes :: proc(project: ^Project, allocator := context.temp_allocator) -> []^Syntax {
	result := make([dynamic]^Syntax, allocator)
	for syntax in syntaxes do if view_enabled(project, syntax.name) do append(&result, syntax)
	return result[:]
}

// load the project's own syntax directories, so what it offers is what its files can use
load_project_syntaxes :: proc(project: ^Project, report: proc(path: string, text: string, diagnostics: []Diagnostic)) {
	for directory in project.syntax_dirs {
		load_syntax_directory(project_path(project, directory), report)
	}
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
