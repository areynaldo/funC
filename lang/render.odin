// Diagnostics as text for a terminal, in the shape rustc uses:
//
//   error[F0012]: `fib2` is not defined
//     --> examples/zoo.func:12:12
//      |
//   12 |     return fib2(n - 1)
//      |            ^^^^ not found in this scope
//      |
//      = help: a similar name exists: `fib`
package lang

import "core:fmt"
import "core:strings"

RESET :: "\x1b[0m"
BOLD :: "\x1b[1m"
RED :: "\x1b[1;31m"
BLUE :: "\x1b[1;34m"
YELLOW :: "\x1b[1;33m"
CYAN :: "\x1b[1;36m"

// what to say under the underlined code when the checker had nothing more specific
default_label :: proc(diagnostic: Diagnostic, allocator := context.temp_allocator) -> string {
	#partial switch diagnostic.code {
	case .Expected:
		return fmt.aprintf("expected %s", expected_list(diagnostic, allocator), allocator = allocator)
	case .Duplicate_Name:   return "defined twice"
	case .Unused_Variable:  return "never read"
	case .Unused_Import:    return "nothing from it is used"
	case .Reserved_Name:    return "this name is taken by the language"
	case .Unknown_Package:  return "no such package"
	case .Trailing_Text:    return "not a declaration"
	case .Too_Deep:         return "too many levels"
	case .Unknown_Directive: return "no such directive"
	case .Argument_Count:
		least, most := diagnostic.numbers[0], diagnostic.numbers[1]
		given := diagnostic.numbers[2]
		switch {
		case most == 0:     return fmt.aprintf("expected no arguments, found %d", given, allocator = allocator)
		case most < 0:      return fmt.aprintf("expected at least %d, found %d", least, given, allocator = allocator)
		case least == most: return fmt.aprintf("expected %d argument%s, found %d", least, least == 1 ? "" : "s", given, allocator = allocator)
		}
		return fmt.aprintf("expected %d to %d, found %d", least, most, given, allocator = allocator)
	}
	return ""
}

// a suggestion the diagnostic carries, or one that follows from its code
default_help :: proc(diagnostic: Diagnostic) -> string {
	#partial switch diagnostic.code {
	case .Reserved_Name:   return "pick another name"
	case .Duplicate_Name:  return "rename one of them, or remove the extra declaration"
	case .Unknown_Package: return "only `core:fmt` is available so far"
	case .Unused_Variable: return "remove it, or start its name with `_` if it is meant to be unused"
	case .Unused_Import:   return "remove the import"
	}
	return ""
}

// the message of a diagnostic as the view the program was written in would say it (`int`, not `i32`)
diagnostic_text :: proc(diagnostic: Diagnostic, syntax: ^Syntax, allocator := context.temp_allocator) -> string {
	return respell(syntax, diagnostic_message(diagnostic, allocator))
}

// messages name types as the language does (`int`, `f64`); in a view with other spellings they're
// written the way that view would: `isize` in Rust, `double` in C. Only what's inside backticks changes
respell :: proc(syntax: ^Syntax, text: string) -> string {
	if syntax == nil || len(syntax.skins) == 0 || strings.index_byte(text, '`') < 0 do return text
	is_word :: proc(character: u8) -> bool {
		return character == '_' || (character >= '0' && character <= '9') || (character >= 'a' && character <= 'z') || (character >= 'A' && character <= 'Z')
	}
	builder := strings.builder_make(context.temp_allocator)
	inside := false
	index := 0
	for index < len(text) {
		character := text[index]
		if character == '`' {
			inside = !inside
			strings.write_byte(&builder, character)
			index += 1
		} else if inside && is_word(character) {
			start := index
			for index < len(text) && is_word(text[index]) do index += 1
			word := text[start:index]
			strings.write_string(&builder, syntax.skins[word] or_else word)
		} else {
			strings.write_byte(&builder, character)
			index += 1
		}
	}
	return strings.to_string(builder)
}

// one diagnostic, ending in a blank line. `color` adds ANSI escapes. `syntax` is the one the source is in
render_diagnostic :: proc(builder: ^strings.Builder, path, source: string, diagnostic: Diagnostic, color: bool, syntax: ^Syntax = nil) {
	paint :: proc(builder: ^strings.Builder, color: bool, style, text: string) {
		if color do strings.write_string(builder, style)
		strings.write_string(builder, text)
		if color do strings.write_string(builder, RESET)
	}
	line, column := line_column(source, diagnostic.start)
	line_start := int(diagnostic.start) - (column - 1)
	line_end := strings.index_byte(source[line_start:], '\n')
	line_end = line_end < 0 ? len(source) : line_start + line_end
	text := strings.trim_right(source[line_start:line_end], "\r")

	// tabs would throw the carets off: they're drawn as four spaces
	expanded := strings.builder_make(context.temp_allocator)
	caret_column := 0
	for index in 0 ..< len(text) {
		if index == column - 1 do caret_column = strings.builder_len(expanded)
		if text[index] == '\t' do strings.write_string(&expanded, "    ")
		else do strings.write_byte(&expanded, text[index])
	}
	if column - 1 >= len(text) do caret_column = strings.builder_len(expanded)
	width := max(1, min(int(diagnostic.end) - int(diagnostic.start), len(text) - (column - 1)))
	if column - 1 >= len(text) do width = 1

	number := fmt.tprintf("%d", line)
	gutter := strings.repeat(" ", len(number), context.temp_allocator)
	label := respell(syntax, diagnostic.label != "" ? diagnostic.label : default_label(diagnostic))
	help := respell(syntax, diagnostic.help != "" ? diagnostic.help : default_help(diagnostic))

	is_warning := diagnostic.severity == .Warning
	accent := is_warning ? YELLOW : RED
	paint(builder, color, accent, fmt.tprintf("%s[%s%04d]", is_warning ? "warning" : "error", is_warning ? "W" : "F", int(diagnostic.code) + 1))
	paint(builder, color, BOLD, fmt.tprintf(": %s\n", respell(syntax, diagnostic_message(diagnostic))))
	strings.write_string(builder, gutter)
	paint(builder, color, BLUE, "--> ")
	fmt.sbprintf(builder, "%s:%d:%d\n", path, line, column)
	strings.write_string(builder, gutter)
	paint(builder, color, BLUE, " |\n")
	paint(builder, color, BLUE, fmt.tprintf("%s | ", number))
	fmt.sbprintf(builder, "%s\n", strings.to_string(expanded))
	strings.write_string(builder, gutter)
	paint(builder, color, BLUE, " | ")
	strings.write_string(builder, strings.repeat(" ", caret_column, context.temp_allocator))
	carets := strings.repeat("^", width, context.temp_allocator)
	paint(builder, color, accent, label != "" ? fmt.tprintf("%s %s", carets, label) : carets)
	strings.write_byte(builder, '\n')
	note := rule_note(diagnostic)
	related_line, related_column := 0, 0
	if diagnostic.related != {} do related_line, related_column = line_column(source, diagnostic.related[0])
	if help != "" || note != "" || related_line > 0 {
		strings.write_string(builder, gutter)
		paint(builder, color, BLUE, " |\n")
	}
	if note != "" {
		strings.write_string(builder, gutter)
		paint(builder, color, BLUE, " = ")
		paint(builder, color, CYAN, "note")
		fmt.sbprintf(builder, ": %s\n", note)
	}
	if related_line > 0 {
		strings.write_string(builder, gutter)
		paint(builder, color, BLUE, " = ")
		paint(builder, color, CYAN, "note")
		fmt.sbprintf(builder, ": `%s` at line %d, column %d is never closed\n", source[diagnostic.related[0]:diagnostic.related[1]], related_line, related_column)
	}
	if help != "" {
		strings.write_string(builder, gutter)
		paint(builder, color, BLUE, " = ")
		paint(builder, color, CYAN, "help")
		fmt.sbprintf(builder, ": %s\n", help)
	}
	strings.write_byte(builder, '\n')
}

// "error: aborting due to 2 previous errors"
// "warning: 2 warnings emitted"
render_warning_summary :: proc(builder: ^strings.Builder, count: int, color: bool) {
	if color do strings.write_string(builder, YELLOW)
	strings.write_string(builder, "warning")
	if color do strings.write_string(builder, RESET + BOLD)
	fmt.sbprintf(builder, ": %s", count == 1 ? "1 warning emitted" : fmt.tprintf("%d warnings emitted", count))
	if color do strings.write_string(builder, RESET)
	strings.write_byte(builder, '\n')
}

render_summary :: proc(builder: ^strings.Builder, count: int, color: bool) {
	if color do strings.write_string(builder, RED)
	strings.write_string(builder, "error")
	if color do strings.write_string(builder, RESET + BOLD)
	fmt.sbprintf(builder, ": aborting due to %s", count == 1 ? "1 previous error" : fmt.tprintf("%d previous errors", count))
	if color do strings.write_string(builder, RESET)
	strings.write_byte(builder, '\n')
}

// "while reading a `call`": the rule that was open where a parse error happened, when that says something
rule_note :: proc(diagnostic: Diagnostic) -> string {
	if diagnostic.code != .Expected do return ""
	#partial switch diagnostic.rule {
	case .None, .File, .Unparsed, .ExpressionStatement: return ""
	}
	return fmt.tprintf("while reading a `%s`", KIND_NAMES[diagnostic.rule])
}

// the message and its suggestion, for a place with no room to draw: an editor's hover
diagnostic_with_help :: proc(diagnostic: Diagnostic, syntax: ^Syntax = nil, allocator := context.temp_allocator) -> string {
	message := respell(syntax, diagnostic_message(diagnostic, allocator))
	help := respell(syntax, diagnostic.help != "" ? diagnostic.help : default_help(diagnostic))
	note := rule_note(diagnostic)
	if note != "" do message = fmt.aprintf("%s\nnote: %s", message, note, allocator = allocator)
	if diagnostic.related != {} do message = fmt.aprintf("%s\nnote: the bracket that was opened earlier is never closed", message, allocator = allocator)
	if help == "" do return message
	return fmt.aprintf("%s\nhelp: %s", message, help, allocator = allocator)
}
