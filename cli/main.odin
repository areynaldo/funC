// funC command line: check, convert and compile .func files (or views, by their extension).
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:terminal"

import "../backends/c89"
import "../build"
import "../lang"
import "../meta"

USAGE :: `usage: funC <command> [--syntaxes <dir>]... <arguments>

commands:
  check <file>                  parse and check, print diagnostics
  print <file> <syntax>         print the program in another syntax
  highlight <file> [<syntax>]   the same, as JSON with highlighting tokens: {text, tokens: [{start, length, kind}]};
                                without a syntax, the file as it is, the way an editor shows it
  c89 <file> [<output.c>]       compile to C89 (stdout without an output file)
  build <file> [-o <program>]   compile to an executable with a C compiler (zig, gcc, clang or tcc)
  run <file> [<arguments>]      build and run
  test <file>                   build and run the #test procedures; the exit code is the number that failed
  expand <file> [<syntax>]      the program with what its #meta procedures print added (default syntax: odin)
  profile <file>                where the time goes (build with -define:PROFILE=true to see inside the parser)
  syntaxes                      list the available syntaxes
  version                       the version and the format of the files

<file> is a .func file or a view (hello.func.fpy, hello.fc, ...): its extension picks the syntax.
--syntaxes loads every .syntax file in a directory; a name that's taken replaces the built-in.
Programs that call C libraries (#foreign, #link) need include, libs and flags in the project.
--meta runs #meta procedures even if the project doesn't say meta = on.
The project is the nearest func.project above the file: which views are offered, extra syntax
directories, whether metaprograms run and which tcc runs them.
`

// rustc-style: the line with the mistake underlined, a label and a suggestion. Colored on a terminal
print_diagnostics :: proc(path, source: string, diagnostics: []lang.Diagnostic, syntax: ^lang.Syntax = nil) {
	color := terminal.color_enabled && terminal.is_terminal(os.stderr)
	builder := strings.builder_make()
	for diagnostic in diagnostics do lang.render_diagnostic(&builder, path, source, diagnostic, color, syntax)
	if len(diagnostics) > 0 do lang.render_summary(&builder, len(diagnostics), color)
	fmt.eprint(strings.to_string(builder))
}

report_syntax_file :: proc(path, text: string, diagnostics: []lang.Diagnostic) {
	print_diagnostics(path, text, diagnostics)
}

Highlight_Token :: struct {
	start, length: u32,
	kind:          string,
}

highlight_tokens :: proc(tree: ^lang.Tree) -> []Highlight_Token {
	tokens := lang.semantic_tokens(tree, context.allocator)
	result := make([]Highlight_Token, len(tokens))
	for token, index in tokens do result[index] = {token.start, token.length, fmt.aprint(token.kind)}
	return result
}

project: lang.Project
force_meta: bool

// the project of a file (or of the current folder): loads the syntaxes it brings
open_project :: proc(path: string) {
	found_path: string
	found: bool
	project, found_path, found = lang.find_project(path)
	if found {
		// the project file's own mistakes are reported where they are
		text, _ := os.read_entire_file_from_path(found_path, context.temp_allocator)
		_, errors := lang.parse_project(string(text), "", context.temp_allocator)
		print_diagnostics(found_path, string(text), errors[:])
	}
	lang.load_project_syntaxes(&project, report_syntax_file)
	if force_meta do project.meta = true
}

// parse and check; false (and diagnostics printed) when there are errors.
// `root` is the file as written, `program` that and what its metaprograms printed (the same when it has none)
load_program :: proc(path: string, tree: ^lang.Tree) -> (root, program: lang.Node_Id, source: string, ok: bool) {
	open_project(path)
	// the source lives with the tree, as long as the diagnostics that point into it
	data, err := os.read_entire_file_from_path(path, lang.tree_allocator(tree))
	if err != nil {
		fmt.eprintf("funC: cannot read %s: %v\n", path, err)
		return 0, 0, "", false
	}
	source = string(data)
	syntax := lang.find_syntax_for_path(path)
	if syntax == nil do syntax = lang.find_syntax("func")
	diagnostics: [dynamic]lang.Diagnostic
	root, diagnostics = lang.parse(tree, syntax, source)
	syntax_errors := len(diagnostics)
	program = root
	if syntax_errors == 0 do program = meta.expand(tree, root, &project, &diagnostics)
	reported := len(diagnostics)
	lang.check(tree, program, &diagnostics)
	// like rustc: the checker's complaints about code that didn't parse or expand are only noise
	if reported > 0 do resize(&diagnostics, reported)
	print_diagnostics(path, source, diagnostics[:], syntax)
	return root, program, source, root != 0 && len(diagnostics) == 0
}

// a view by name, for printing: it has to exist and the project has to offer it
find_view :: proc(name: string) -> ^lang.Syntax {
	syntax := lang.find_syntax(name)
	if syntax == nil || !lang.view_enabled(&project, name) {
		fmt.eprintf("funC: no view named %s here, see `funC syntaxes`\n", name)
		os.exit(2)
	}
	return syntax
}

main :: proc() {
	arguments := make([dynamic]string)
	for index := 1; index < len(os.args); index += 1 {
		if os.args[index] == "--meta" {
			force_meta = true
			continue
		}
		if os.args[index] == "--syntaxes" && index + 1 < len(os.args) {
			lang.load_syntax_directory(os.args[index + 1], report_syntax_file)
			index += 1
			continue
		}
		append(&arguments, os.args[index])
	}
	if len(arguments) == 0 {
		fmt.eprint(USAGE)
		os.exit(2)
	}

	tree: lang.Tree
	lang.tree_init(&tree)
	switch arguments[0] {
	case "check":
		if len(arguments) != 2 do break
		_, _, _, ok := load_program(arguments[1], &tree)
		os.exit(ok ? 0 : 1)

	case "print":
		if len(arguments) != 3 do break
		root, _, _, ok := load_program(arguments[1], &tree)
		syntax := find_view(arguments[2])
		if root == 0 do os.exit(1)
		fmt.println(lang.print_tree(&tree, syntax, root))
		os.exit(ok ? 0 : 1)

	case "expand":
		if len(arguments) != 2 && len(arguments) != 3 do break
		_, program, _, ok := load_program(arguments[1], &tree)
		syntax := find_view(len(arguments) == 3 ? arguments[2] : "odin")
		if program == 0 do os.exit(1)
		fmt.println(lang.print_tree(&tree, syntax, program))
		os.exit(ok ? 0 : 1)

	case "c89":
		if len(arguments) != 2 && len(arguments) != 3 do break
		_, program, source, ok := load_program(arguments[1], &tree)
		if !ok do os.exit(1)
		diagnostics: [dynamic]lang.Diagnostic
		output := c89.generate(&tree, program, &diagnostics)
		if len(diagnostics) > 0 {
			print_diagnostics(arguments[1], source, diagnostics[:], lang.find_syntax_for_path(arguments[1]))
			os.exit(1)
		}
		if len(arguments) == 2 {
			fmt.print(output)
		} else if err := os.write_entire_file_from_string(arguments[2], output); err != nil {
			fmt.eprintf("funC: cannot write %s: %v\n", arguments[2], err)
			os.exit(1)
		}
		os.exit(0)

	case "build", "run", "test":
		if len(arguments) < 2 do break
		if arguments[0] == "test" && len(arguments) != 2 do break
		output := ""
		rest := arguments[2:]
		if arguments[0] == "build" && len(arguments) == 4 && arguments[2] == "-o" do output, rest = arguments[3], nil
		else if arguments[0] == "build" && len(arguments) != 2 do break
		_, program, source, ok := load_program(arguments[1], &tree)
		if !ok do os.exit(1)
		diagnostics: [dynamic]lang.Diagnostic
		c_source := c89.generate(&tree, program, &diagnostics, testing = arguments[0] == "test")
		if len(diagnostics) > 0 {
			print_diagnostics(arguments[1], source, diagnostics[:], lang.find_syntax_for_path(arguments[1]))
			os.exit(1)
		}
		extension := ODIN_OS == .Windows ? ".exe" : ""
		if output == "" {
			name := strings.concatenate({filepath.stem(arguments[1]), extension})
			if arguments[0] != "build" do output = filepath.join({os.temp_dir(context.allocator) or_else ".", name}) or_else name
			else do output = name
		}
		built, messages := build.compile(&tree, program, c_source, &project, output)
		if messages != "" do fmt.eprintln(messages)
		if !built do os.exit(1)
		if arguments[0] == "build" {
			fmt.printfln("built %s", output)
			os.exit(0)
		}
		code, started := build.run(output, rest)
		if !started {
			fmt.eprintf("funC: cannot run %s\n", output)
			os.exit(1)
		}
		os.exit(code)

	case "highlight":
		if len(arguments) != 2 && len(arguments) != 3 do break
		root, _, source, _ := load_program(arguments[1], &tree)
		text, view := source, &tree
		if len(arguments) == 3 {
			syntax := find_view(arguments[2])
			if root == 0 do os.exit(1)
			// tokens come from parsing the printed text, as an editor showing the view would
			text = lang.print_tree(&tree, syntax, root)
			view = new(lang.Tree)
			lang.tree_init(view)
			lang.parse(view, syntax, text)
		}
		output := struct {
			text:   string,
			tokens: []Highlight_Token,
		}{text, highlight_tokens(view)}
		data, err := json.marshal(output)
		if err != nil {
			fmt.eprintln("funC: cannot encode:", err)
			os.exit(1)
		}
		fmt.println(string(data))
		os.exit(0)

	case "profile":
		if len(arguments) != 2 do break
		os.exit(profile_command(arguments[1]) ? 0 : 1)
	case "version", "--version":
		fmt.printfln("funC %s (format %d)", lang.VERSION, lang.FORMAT)
		os.exit(0)
	case "syntaxes":
		open_project(".")
		for syntax in lang.enabled_syntaxes(&project) do fmt.printf("%-10s %-8s %s\n", syntax.name, syntax.extension, syntax.title)
		os.exit(0)
	}
	fmt.eprint(USAGE)
	os.exit(2)
}
