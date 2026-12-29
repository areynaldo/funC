// funC in the browser: the same parser, printer, checker and C89 backend, built to WebAssembly.
//
//     odin build web -target:js_wasm32 -out:func.wasm
//
// There are no strings across the boundary, only memory: the page asks `alloc` for room, writes its text
// there, calls `convert`, then reads the answer from `result` and `errors`. See web/func.js.
package web

import "base:runtime"
import "core:fmt"
import "core:strings"

import "../backends/c89"
import "../lang"

tree: lang.Tree
result: string // the last answer: a view, or C
errors: string // one problem per line, `line:column: message`

main :: proc() {
	lang.tree_init(&tree)
	init_document()
}

@(export)
alloc :: proc "c" (size: int) -> rawptr {
	context = runtime.default_context()
	data, _ := runtime.mem_alloc(size)
	return raw_data(data)
}

@(export)
dealloc :: proc "c" (pointer: rawptr) {
	context = runtime.default_context()
	runtime.mem_free(pointer)
}

@(export)
result_pointer :: proc "c" () -> rawptr {
	return raw_data(result)
}

@(export)
result_length :: proc "c" () -> int {
	return len(result)
}

@(export)
errors_pointer :: proc "c" () -> rawptr {
	return raw_data(errors)
}

@(export)
errors_length :: proc "c" () -> int {
	return len(errors)
}

// the views there are, one per line: `name`, a tab, `title`, a tab, `extension`
@(export)
list_syntaxes :: proc "c" () -> int {
	context = runtime.default_context()
	builder := strings.builder_make()
	for syntax in lang.syntaxes {
		fmt.sbprintf(&builder, "%s\t%s\t%s\n", syntax.name, syntax.title != "" ? syntax.title : syntax.name, syntax.extension)
	}
	set_result(strings.to_string(builder), "")
	return len(result)
}

// Read `source` in the view `from` and write it in the view `to`, or as C89 when `to` is "c89" (the C view is "c"), or with its macros "expanded", or its loops "unrolled". Returns 0 when
// the source was fine, the number of problems otherwise (the answer is still there if there is a tree)
@(export)
convert :: proc "c" (source_pointer: [^]u8, source_length: int, from_pointer: [^]u8, from_length: int, to_pointer: [^]u8, to_length: int) -> int {
	context = runtime.default_context()
	source := string(source_pointer[:source_length])
	from, to := string(from_pointer[:from_length]), string(to_pointer[:to_length])
	reader := lang.find_syntax(from)
	if reader == nil {
		set_result("", fmt.tprintf("0:0: no view named %q", from))
		return 1
	}
	lang.tree_reset(&tree)
	root, diagnostics := lang.parse(&tree, reader, strings.clone(source, lang.tree_allocator(&tree)))
	problems := make([dynamic]string, context.temp_allocator)
	if to == "c89" {
		project: lang.Project
		root = lang.resolve_packages(&tree, root, &project, &diagnostics)
		if len(diagnostics) == 0 do root = lang.expand_macros(&tree, root, &diagnostics)
		if len(diagnostics) == 0 do lang.check(&tree, root, &diagnostics)
		output: string
		if root != 0 && len(diagnostics) == 0 do output = c89.generate(&tree, root, &diagnostics, context.temp_allocator)
		report(&problems, source, diagnostics[:], reader)
		set_result(output, strings.join(problems[:], "\n", context.temp_allocator))
		free_all(context.temp_allocator)
		return len(problems)
	}
	// two displays of the same tree, written in the view it was read in: macros expanded, and loops written out
	writer := to == "expanded" || to == "unrolled" ? reader : lang.find_syntax(to)
	if to == "expanded" || to == "unrolled" {
		if root != 0 do root = lang.expand_macros(&tree, root, &diagnostics)
		if to == "unrolled" && root != 0 do root = lang.unroll_loops(&tree, root)
	}
	if writer == nil {
		set_result("", fmt.tprintf("0:0: no view named %q", to))
		return 1
	}
	report(&problems, source, diagnostics[:], reader)
	text := ""
	if root != 0 do text = lang.print_tree(&tree, writer, root, context.temp_allocator)
	set_result(text, strings.join(problems[:], "\n", context.temp_allocator))
	free_all(context.temp_allocator)
	return len(problems)
}

report :: proc(problems: ^[dynamic]string, source: string, diagnostics: []lang.Diagnostic, syntax: ^lang.Syntax) {
	for diagnostic in diagnostics {
		line, column := lang.line_column(source, diagnostic.start)
		append(problems, fmt.tprintf("%d:%d: %s", line, column, lang.diagnostic_text(diagnostic, syntax, context.temp_allocator)))
	}
}

// the answer lives until the next call
set_result :: proc(text, problems: string) {
	delete(result)
	delete(errors)
	result, errors = strings.clone(text), strings.clone(problems)
}
