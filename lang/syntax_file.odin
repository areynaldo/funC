// Syntax files: `key = value` lines. Settings configure the syntax, and each rule says how one
// node kind is written. The format is documented at the top of syntaxes/c.syntax.
package lang

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"

Rule_Token_Kind :: enum u8 {
	Word,
	Literal,
	Colon,
	Star,
	Bang,
	Bar,
	Plus,
	Open_Bracket,
	Close_Bracket,
}

Rule_Token :: struct {
	kind:       Rule_Token_Kind,
	text:       string, // Literal: unescaped
	start, end: int, // in the file
}

Syntax_Loader :: struct {
	syntax:      ^Syntax,
	source:      string,
	arena:       runtime.Allocator, // the syntax's own: what the syntax keeps
	temporary:   runtime.Allocator, // scratch: what loading needs only while it runs
	output:      runtime.Allocator, // the caller's: diagnostics and their messages
	diagnostics: [dynamic]Diagnostic,
	inherited_directives, inherited_alternates: int, // how many of the syntax's are the parent's: a file can replace those
}

loader_error :: proc(loader: ^Syntax_Loader, start, end: int, format: string, args: ..any) {
	append(
		&loader.diagnostics,
		Diagnostic{code = .Invalid_Syntax, start = u32(start), end = u32(end), detail = fmt.aprintf(format, ..args, allocator = loader.output)},
	)
}

// On success the syntax is compiled and ready; on errors it's incomplete and should be destroyed.
// The diagnostics and their messages are allocated with `allocator`, which must not be the scratch arena: loading
// takes scratch space itself and gives it back on return, and the diagnostics would go with it
load_syntax :: proc(syntax: ^Syntax, text: string, allocator := context.temp_allocator) -> [dynamic]Diagnostic {
	scratch := scratch_begin()
	defer scratch_end(scratch)
	loader := Syntax_Loader {
		syntax      = syntax,
		temporary   = scratch.allocator,
		output      = allocator,
		diagnostics = make([dynamic]Diagnostic, allocator),
	}
	if virtual.arena_init_growing(&syntax.arena) != nil {
		loader_error(&loader, 0, 0, "out of memory")
		return loader.diagnostics
	}
	loader.arena = virtual.arena_allocator(&syntax.arena)
	loader.source = strings.clone(text, loader.arena)
	syntax.reserved = make(map[string]bool, loader.arena)
	syntax.skin_names = make(map[string]string, loader.arena)
	syntax.skins = make(map[string]string, loader.arena)
	syntax.directives = make([dynamic]Directive_Rule, loader.arena)
	syntax.alternates = make([dynamic]Alternate, loader.arena)
	syntax.spacing = 1

	// `extends = odin`: start from another syntax's rules and settings, and say only what differs
	if parent_name, line_start, line_end, extends := find_extends(loader.source); extends {
		if parent := find_syntax(parent_name); parent != nil do inherit(&loader, parent)
		else do loader_error(&loader, line_start, line_end, "no syntax named `%s` to extend (it has to be loaded before this one)", parent_name)
	}

	defined: bit_set[Node_Kind]
	for line_start := 0; line_start < len(loader.source); {
		line_end := strings.index_byte(loader.source[line_start:], '\n')
		line_end = line_end < 0 ? len(loader.source) : line_start + line_end
		load_line(&loader, line_start, line_end, &defined)
		line_start = line_end + 1
	}

	if syntax.name == "" do loader_error(&loader, 0, 0, "missing `name = ...`")
	if syntax.extension == "" do loader_error(&loader, 0, 0, "missing `extension = ...`, e.g. `extension = .fmy`")
	if syntax.title == "" do syntax.title = syntax.name
	// a kind the file doesn't spell is written the way the tree is: `(while (lt (id "i") (int 3)) ...)`.
	// Those rules are delimited at both ends, so they read back in any syntax
	tree_form := find_syntax("func")
	for _, kind in FIELDS {
		if kind == .None || kind == .Unparsed || kind in defined || len(syntax.rules[kind]) > 0 do continue
		if tree_form != nil && tree_form != syntax && syntax.name != "func" {
			syntax.rules[kind] = clone_parts(tree_form.rules[kind], loader.arena)
			// the tree form is free layout: its closing `)` can follow the last line of a list. Where lines matter,
			// a list with one item to a line must end with a line of its own
			if syntax.layout != .Free do for part, index in syntax.rules[kind] {
				if part.kind == .SlotList && part.text == "\n" && index + 2 < len(syntax.rules[kind]) && syntax.rules[kind][index + 1].kind == .Dedent && syntax.rules[kind][index + 2].kind == .Literal {
					with_break := make([dynamic]Syntax_Part, 0, len(syntax.rules[kind]) + 1, loader.arena)
					append(&with_break, ..syntax.rules[kind][:index + 2])
					append(&with_break, Syntax_Part{kind = .Newline})
					append(&with_break, ..syntax.rules[kind][index + 2:])
					syntax.rules[kind] = with_break[:]
					break
				}
			}
			// items separated by a space only are told apart by being single words: anything longer
			// (`a > 0`) needs the group, or `(directive "assert" a > 0 b)` reads as one expression
			for &part in syntax.rules[kind] do if part.kind == .SlotList && strings.trim_space(part.text) == "" {
				part.bare &= PRIMARY
			}
		} else {
			loader_error(&loader, 0, 0, "missing a rule for `%s`: the tree form needs every kind", KIND_NAMES[kind])
		}
	}
	syntax.has_alternate = {}
	for alternate in syntax.alternates do syntax.has_alternate += {alternate.kind}
	for alternate in syntax.alternates do if !is_postfix(alternate.kind, syntax.rules[alternate.kind]) {
		loader_error(&loader, 0, 0, "`%s.%s`: only a kind that continues an expression (a call, a selection, an index) can be written another way", KIND_NAMES[alternate.kind], alternate.name)
	}
	// what precedence or a `!` wraps children in, unless the file says otherwise
	if syntax.group_open == "" do syntax.group_open, syntax.group_close = "(", ")"
	if len(loader.diagnostics) == 0 do apply_precedence(&loader)
	if len(loader.diagnostics) == 0 do compile_syntax(syntax)
	return loader.diagnostics
}

// the value of `extends = name`, and where the line is
find_extends :: proc(source: string) -> (name: string, start, end: int, found: bool) {
	for line_start := 0; line_start < len(source); {
		line_end := strings.index_byte(source[line_start:], '\n')
		line_end = line_end < 0 ? len(source) : line_start + line_end
		line := strings.trim_space(source[line_start:line_end])
		if strings.has_prefix(line, "extends") {
			rest := strings.trim_space(line[len("extends"):])
			if strings.has_prefix(rest, "=") do return strings.trim_space(rest[1:]), line_start, line_end, true
		}
		line_start = line_end + 1
	}
	return
}

// what a syntax that extends another starts with: its settings, spellings and rules
inherit :: proc(loader: ^Syntax_Loader, parent: ^Syntax) {
	syntax := loader.syntax
	syntax.comment, syntax.layout, syntax.spacing = strings.clone(parent.comment, loader.arena), parent.layout, parent.spacing
	syntax.group_open, syntax.group_close = strings.clone(parent.group_open, loader.arena), strings.clone(parent.group_close, loader.arena)
	for kind in Node_Kind do syntax.rules[kind] = clone_parts(parent.rules[kind], loader.arena)
	for spelling, name in parent.skin_names {
		syntax.skin_names[strings.clone(spelling, loader.arena)] = strings.clone(name, loader.arena)
		syntax.skins[strings.clone(name, loader.arena)] = strings.clone(spelling, loader.arena)
		syntax.reserved[strings.clone(spelling, loader.arena)] = true
	}
	for directive in parent.directives {
		append(&syntax.directives, Directive_Rule{strings.clone(directive.name, loader.arena), clone_parts(directive.parts, loader.arena)})
	}
	for alternate in parent.alternates {
		copied := alternate
		copied.name = strings.clone(alternate.name, loader.arena)
		copied.parts = clone_parts(alternate.parts, loader.arena)
		append(&syntax.alternates, copied)
	}
	syntax.has_alternate = parent.has_alternate
	loader.inherited_directives, loader.inherited_alternates = len(syntax.directives), len(syntax.alternates)
}

clone_parts :: proc(parts: []Syntax_Part, allocator: runtime.Allocator) -> []Syntax_Part {
	copied := make([]Syntax_Part, len(parts), allocator)
	for part, index in parts {
		copied[index] = part
		copied[index].text = strings.clone(part.text, allocator)
		copied[index].empty = strings.clone(part.empty, allocator)
	}
	return copied
}

// the first or last part that writes something, skipping layout
edge_part :: proc(rule: []Syntax_Part, last: bool) -> (index: int, ok: bool) {
	for step in 0 ..< len(rule) {
		index = last ? len(rule) - 1 - step : step
		if rule[index].kind != .Indent && rule[index].kind != .Dedent do return index, true
	}
	return 0, false
}

is_open :: proc(part: Syntax_Part) -> bool {
	return part.kind == .Slot || part.kind == .SlotList || part.kind == .Optional
}

// Where a child expression needs the group around it, worked out from PRECEDENCE.
// It only matters at the open ends of a rule: in `left ' + ' right`, a child that is itself open
// on the facing side would swallow or be swallowed by the operator. `(a or b) + c` keeps its group
// because `or` binds looser than `+`; `a - (b - c)` keeps it because operators group to the left.
// A child delimited on that side, like Lisp's `(+ a b)`, never needs one
apply_precedence :: proc(loader: ^Syntax_Loader) {
	syntax := loader.syntax
	open_start, open_end: bit_set[Node_Kind]
	for rule, kind in syntax.rules {
		if first, ok := edge_part(rule, false); ok && is_open(rule[first]) do open_start += {kind}
		if last, ok := edge_part(rule, true); ok && is_open(rule[last]) do open_end += {kind}
	}
	narrow :: proc(rule: []Syntax_Part, kind: Node_Kind, open_start, open_end: bit_set[Node_Kind]) {
		precedence := PRECEDENCE[kind]
		if precedence == 0 do return
		first, has_first := edge_part(rule, false)
		last, has_last := edge_part(rule, true)
		for child in EXPRESSION {
			child_precedence := PRECEDENCE[child]
			if has_first && (rule[first].kind == .Slot || rule[first].kind == .SlotList || rule[first].kind == .Head) && child in open_end && child_precedence < precedence {
				rule[first].bare -= {child}
			}
			if has_last && (rule[last].kind == .Slot || rule[last].kind == .SlotList || rule[last].kind == .Tail) && child in open_start && child_precedence <= precedence {
				rule[last].bare -= {child}
			}
		}
	}
	for &rule, kind in syntax.rules do narrow(rule, kind, open_start, open_end)
	for &alternate in syntax.alternates do narrow(alternate.parts, alternate.kind, open_start, open_end)
}

merge_bytes :: proc(into: ^Byte_Set, more: Byte_Set) {
	for allowed, character in more do if allowed do into[character] = true
}

any_byte :: proc(set: ^Byte_Set) {
	for &allowed in set do allowed = true
}

// The text a rule opens with, which tells it from the others before it is tried (see cannot_start)
compute_leads :: proc(syntax: ^Syntax) {
	for kind in Node_Kind {
		syntax.lead[kind], syntax.lead_after_name[kind], syntax.lead_in_line[kind], syntax.lead_type_then[kind] = "", "", "", ""
		rule := syntax.rules[kind]
		if len(rule) > 1 && rule[0].kind == .Name && rule[1].kind == .Literal && !is_postfix(kind, rule) {
			after := strings.trim_space(rule[1].text)
			// only text that can't be taken for part of the name: a symbol, not a word that follows it
			if after != "" && !is_word(after[0]) do syntax.lead_after_name[kind] = after
		}
		if len(rule) > 1 && rule[0].kind == .Slot && rule[1].kind == .Literal && !is_postfix(kind, rule) {
			text := rule[1].text
			trimmed := strings.trim_space(text)
			// an operator after an expression, as an assignment has: `x += 1` has to have its ` += ` on the line
			if trimmed != "" && !is_word(trimmed[0]) && strings.has_prefix(text, " ") && strings.has_suffix(text, " ") && kind != .CompositeLiteral do syntax.lead_in_line[kind] = text
			if kind == .CompositeLiteral && trimmed != "" && !strings.has_prefix(text, " ") do syntax.lead_type_then[kind] = text
		}
		if len(rule) > 0 && rule[0].kind == .Literal && !is_postfix(kind, rule) do syntax.lead[kind] = strings.trim_left_space(rule[0].text)
	}
}

// the first byte of `text` (past spaces) goes in `set`; true when there is none, so what follows can start it
add_first_byte :: proc(set: ^Byte_Set, text: string) -> (nullable: bool) {
	trimmed := strings.trim_left_space(text)
	if trimmed == "" do return true
	set[trimmed[0]] = true
	return false
}

// the bytes `parts` can begin with, and whether they can match nothing at all
first_of :: proc(syntax: ^Syntax, parts: []Syntax_Part, set: ^Byte_Set) -> (nullable: bool) {
	for index := 0; index < len(parts); index += 1 {
		part := parts[index]
		switch part.kind {
		case .Literal:
			if !add_first_byte(set, part.text) do return false
		case .Name:
			for character in 0 ..< 256 do if is_word(u8(character)) && !(character >= '0' && character <= '9') do set[character] = true
			return false
		case .Number, .Float:
			for character in '0' ..= '9' do set[character] = true
			return false
		case .Quoted, .Escaped:
			set['"'] = true
			return false
		case .Char:
			set['\''] = true
			return false
		case .Slot, .SlotList, .Head, .Tail:
			for kind in part.allow do merge_bytes(set, syntax.first[kind])
			if syntax.group_open != "" do add_first_byte(set, syntax.group_open)
			if part.kind == .Slot || part.kind == .Head do return false
			// a list may be empty, and may be written before its first item
			if part.before || part.wrap do add_first_byte(set, part.text)
			if part.empty != "" do add_first_byte(set, part.empty)
		case .Newline:
			set['\n'] = true
		case .Indent, .Dedent:
		case .Optional:
			group, rest := parts[index + 1:][:part.length], parts[index + 1 + int(part.length):]
			rest_set: Byte_Set
			rest_nullable := first_of(syntax, rest, &rest_set)
			group_nullable := first_of(syntax, group, set)
			if group_nullable do merge_bytes(set, rest_set)
			if add_first_byte(set, part.text) do merge_bytes(set, rest_set)
			return rest_nullable
		}
	}
	return true
}

// The bytes each kind's rule can begin with, so the parser doesn't try a kind that can't match what's
// next. Worked out by iterating to a fixed point, because a rule starts with whatever its first
// slot's kinds start with. Anything that can't be told (a rule that may be empty) allows every byte.
compute_first_bytes :: proc(syntax: ^Syntax) {
	compute_leads(syntax)
	for changed := true; changed; {
		changed = false
		for kind in Node_Kind {
			set: Byte_Set
			if first_of(syntax, syntax.rules[kind], &set) do any_byte(&set)
			if kind == .Directive do for override in syntax.directives {
				if first_of(syntax, override.parts, &set) do any_byte(&set)
			}
			if len(syntax.rules[kind]) == 0 do continue
			if set != syntax.first[kind] do syntax.first[kind], changed = set, true
		}
	}
	// after the leading slot of a postfix rule comes its operator, which says whether it's worth trying
	for kind in Node_Kind {
		rule := syntax.rules[kind]
		if !is_postfix(kind, rule) do continue
		set: Byte_Set
		if first_of(syntax, rule[1:], &set) do any_byte(&set)
		syntax.follow[kind] = set
	}
	// another way to write a postfix kind continues an expression with its own bytes (`|>` for a pipe)
	for alternate in syntax.alternates {
		set: Byte_Set
		if first_of(syntax, alternate.parts[1:], &set) do any_byte(&set)
		merge_bytes(&syntax.follow[alternate.kind], set)
	}
	compute_start_tables(syntax)
}

// per byte, the kinds that can start with it
compute_start_tables :: proc(syntax: ^Syntax) {
	syntax.plain, syntax.postfix = {}, {}
	syntax.starts, syntax.continues = {}, {}
	for kind in Node_Kind {
		rule := syntax.rules[kind]
		if len(rule) == 0 do continue
		postfix := is_postfix(kind, rule)
		if postfix do syntax.postfix += {kind}
		else do syntax.plain += {kind}
		for character in 0 ..< 256 {
			if postfix && syntax.follow[kind][character] do syntax.continues[character] += {kind}
			if !postfix && syntax.first[kind][character] do syntax.starts[character] += {kind}
		}
	}
}

// precompute what the parser's hot loop needs from the rules
compile_syntax :: proc(syntax: ^Syntax) {
	// words the syntax writes itself ("def", "end", "local", a separator's "and", an absent
	// result's "void") can't be names
	// and its runs of punctuation are tokens: `<` doesn't match the start of `<-`
	reserve :: proc(syntax: ^Syntax, text: string) {
		for rest := text; len(rest) > 0; {
			length := 0
			if is_word(rest[0]) {
				for length < len(rest) && is_word(rest[length]) do length += 1
				// `_` before a comma is a name that drops a value (Go's `for _, x := range`, and `a, _ := f()` in any view);
				// `_` alone is a syntax's own word, like GDScript's default case
				drops_a_value := rest[:length] == "_" && length < len(rest) && rest[length] == ','
				if !drops_a_value do syntax.reserved[rest[:length]] = true
			} else if rest[0] != ' ' {
				for length < len(rest) && rest[length] != ' ' && !is_word(rest[length]) do length += 1
				symbol := rest[:length]
				if !slice.contains(syntax.symbols[:], symbol) do append(&syntax.symbols, symbol)
			}
			rest = rest[max(length, 1):]
		}
	}
	first_literal :: proc(rule: []Syntax_Part) -> string {
		for part in rule do if part.kind == .Literal do return strings.trim_space(part.text)
		return ""
	}
	compute_first_bytes(syntax)
	opener := first_literal(syntax.rules[.CompositeLiteral])
	syntax.composite_clashes = opener != "" && opener == first_literal(syntax.rules[.Block])
	syntax.symbols = make([dynamic]string, virtual.arena_allocator(&syntax.arena))
	reserve(syntax, syntax.group_open)
	reserve(syntax, syntax.group_close)
	reserve_rule :: proc(syntax: ^Syntax, rule: []Syntax_Part) {
		for part in rule {
			#partial switch part.kind {
			case .Literal, .Optional:
				reserve(syntax, part.text)
				// `else` joined to `if` is the word `elseif`, which no statement may begin with either
				if part.joined do for other in syntax.rules {
					word := first_literal(other)
					if len(word) > 0 && is_word(word[0]) && other[0].kind == .Literal do reserve(syntax, strings.concatenate({part.text, word}, virtual.arena_allocator(&syntax.arena)))
				}
			case .SlotList:           reserve(syntax, part.text); reserve(syntax, part.empty)
			}
		}
	}
	for rule in syntax.rules do reserve_rule(syntax, rule)
	for override in syntax.directives do reserve_rule(syntax, override.parts)
	for alternate in syntax.alternates do reserve_rule(syntax, alternate.parts)
}

// one `key = value` line of a syntax file, with where its pieces are in the file for the diagnostics
Syntax_Line :: struct {
	key, value:  string,
	key_start:   int,
	key_end:     int,
	value_start: int,
	end:         int,
}

load_line :: proc(loader: ^Syntax_Loader, line_start, line_end: int, defined: ^bit_set[Node_Kind]) {
	line := strings.trim_right(loader.source[line_start:line_end], "\r")
	content := strings.trim_space(line)
	if content == "" || content[0] == '#' do return
	equals := strings.index_byte(line, '=')
	if equals < 0 {
		loader_error(loader, line_start, line_start + len(line), "expected `setting = value` or `kind = parts...`")
		return
	}
	key := strings.trim_space(line[:equals])
	key_start := line_start + strings.index(line, key)
	entry := Syntax_Line {
		key         = key,
		value       = strings.trim_space(line[equals + 1:]),
		key_start   = key_start,
		key_end     = key_start + len(key),
		value_start = line_start + equals + 1,
		end         = line_start + len(line),
	}
	if kind, is_kind := kind_by_name(key); is_kind {
		load_kind_rule(loader, entry, kind, defined)
		return
	}
	if strings.has_prefix(key, "directive.") do load_directive_line(loader, entry)
	else if !load_alternate_line(loader, entry) do load_setting(loader, entry)
}

// `while = 'while ' condition ...`: how this syntax writes one kind
load_kind_rule :: proc(loader: ^Syntax_Loader, entry: Syntax_Line, kind: Node_Kind, defined: ^bit_set[Node_Kind]) {
	if kind in defined^ {
		loader_error(loader, entry.key_start, entry.key_end, "second rule for `%s`", entry.key)
		return
	}
	defined^ += {kind}
	tokens, ok := tokenize_rule(loader, entry.value_start, entry.end)
	if ok do loader.syntax.rules[kind] = load_rule(loader, kind, tokens, entry.key_start, entry.key_end)
}

// `call.pipe = first ' |> ' function '(' rest*', ' ')'`: another way to write a kind. False when the key is not one
load_alternate_line :: proc(loader: ^Syntax_Loader, entry: Syntax_Line) -> bool {
	dot := strings.index_byte(entry.key, '.')
	if dot <= 0 do return false
	kind, is_kind := kind_by_name(entry.key[:dot])
	name := entry.key[dot + 1:]
	// `type.f64 = double` is a spelling of a primitive, not an alternate of a kind
	if entry.key[:dot] == "type" do for primitive in PRIMITIVE_NAMES do if primitive != "" && primitive == name do return false
	if !is_kind do return false
	if !all_words(name) || name == "" {
		loader_error(loader, entry.key_start, entry.key_end, "a name for another way to write `%s` is one word, like `%s.pipe`", entry.key[:dot], entry.key[:dot])
		return true
	}
	tokens, ok := tokenize_rule(loader, entry.value_start, entry.end)
	if ok do load_alternate(loader, kind, name, tokens, entry.key_start, entry.key_end)
	return true
}

// `directive.macro = '@macro' [newline target]`: how this syntax writes one directive
load_directive_line :: proc(loader: ^Syntax_Loader, entry: Syntax_Line) {
	syntax := loader.syntax
	name := entry.key[len("directive."):]
	if find_directive(name) == nil || !all_words(name) {
		names := make([dynamic]string, 0, len(DIRECTIVES), loader.temporary)
		for info in DIRECTIVES do append(&names, info.name)
		loader_error(loader, entry.key_start, entry.key_end, "no directive `%s`; the directives are %s", name, strings.join(names[:], ", ", loader.temporary))
		return
	}
	for index := 0; index < len(syntax.directives); index += 1 {
		if syntax.directives[index].name != name do continue
		if index >= loader.inherited_directives {
			loader_error(loader, entry.key_start, entry.key_end, "second rule for `%s`", entry.key)
			return
		}
		ordered_remove(&syntax.directives, index) // the parent's spelling is replaced by this one
		loader.inherited_directives -= 1
		break
	}
	tokens, ok := tokenize_rule(loader, entry.value_start, entry.end)
	if !ok do return
	parts := load_rule(loader, .Directive, tokens, entry.key_start, entry.key_end, name)
	if len(parts) == 0 || parts[0].kind != .Literal {
		loader_error(loader, entry.key_start, entry.key_end, "a rule for one directive starts with the text that says which: `directive.%s = '@%s' ...`", name, name)
		return
	}
	append(&syntax.directives, Directive_Rule{strings.clone(name, loader.arena), parts})
}

// the settings: name, title, extension, comment, layout, spacing, group, and the spellings of the primitive types
load_setting :: proc(loader: ^Syntax_Loader, entry: Syntax_Line) {
	syntax, key, value := loader.syntax, entry.key, entry.value
	switch key {
	case "name":
		syntax.name = value
	case "title":
		syntax.title = value
	case "extension":
		if len(value) < 2 || value[0] != '.' do loader_error(loader, entry.value_start, entry.end, "an extension starts with a dot, like `.fmy`")
		syntax.extension = value
	case "extends":
		// handled before the first line (find_extends)
	case "spelling_mark":
		syntax.mark = value
	case "comment":
		syntax.comment = value
	case "spacing":
		lines, ok := strconv.parse_int(value)
		if !ok || lines < 0 || lines > 3 {
			loader_error(loader, entry.value_start, entry.end, "spacing is how many blank lines go around a procedure: 0 to 3")
			return
		}
		syntax.spacing = lines
	case "layout":
		switch value {
		case "lines":  syntax.layout = .Lines
		case "indent": syntax.layout = .Indent
		case "free":   syntax.layout = .Free
		case:          loader_error(loader, entry.value_start, entry.end, "layout is `lines`, `indent` or `free`")
		}
	case "group":
		tokens, ok := tokenize_rule(loader, entry.value_start, entry.end)
		if !ok do return
		if len(tokens) != 2 || tokens[0].kind != .Literal || tokens[1].kind != .Literal {
			loader_error(loader, entry.value_start, entry.end, "group is two literals, like `group = '(' ')'`")
			return
		}
		syntax.group_open, syntax.group_close = tokens[0].text, tokens[1].text
	case:
		// `type.f64 = double`: what this syntax calls a primitive type
		for name, kind in PRIMITIVE_NAMES do if name != "" && strings.has_prefix(key, "type.") && name == key[len("type."):] && kind != .Allocator && kind != .Context {
			if value == "" || !all_words(value) {
				loader_error(loader, entry.value_start, entry.end, "a type's spelling is one word, like `%s = double`", key)
				return
			}
			syntax.skin_names[value] = name
			syntax.skins[name] = value
			syntax.reserved[value] = true
			return
		}
		kinds := make([dynamic]string, 0, len(Node_Kind), loader.temporary)
		for name, kind in KIND_NAMES do if kind != .None do append(&kinds, name)
		loader_error(
			loader,
			entry.key_start,
			entry.key_end,
			"unknown setting `%s`: settings are name, title, extension, comment, layout, spacing and group, `type.f64 = double` gives a primitive type another spelling, and rules are named after node kinds (%s)",
			key,
			strings.join(kinds[:], ", ", loader.temporary),
		)
	}
}

// `call.pipe = first ' |> ' function '(' rest*', ' ')' when first call`
load_alternate :: proc(loader: ^Syntax_Loader, kind: Node_Kind, name: string, tokens: [dynamic]Rule_Token, key_start, key_end: int) {
	for index := 0; index < len(loader.syntax.alternates); index += 1 {
		existing := loader.syntax.alternates[index]
		if existing.kind != kind || existing.name != name do continue
		if index >= loader.inherited_alternates {
			loader_error(loader, key_start, key_end, "second rule for `%s.%s`", KIND_NAMES[kind], name)
			return
		}
		ordered_remove(&loader.syntax.alternates, index) // the parent's is replaced by this one
		loader.inherited_alternates -= 1
		break
	}
	not_imported := false
	tokens := tokens[:]
	for token, index in tokens do if token.kind == .Word && token.text == "unless" {
		if index + 2 != len(tokens) || tokens[index + 1].text != "imported" {
			loader_error(loader, token.start, token.end, "`unless` is followed by `imported`, last in the rule")
			return
		}
		not_imported = true
		tokens = tokens[:index]
		break
	}
	rule_tokens := make([dynamic]Rule_Token, loader.temporary)
	append(&rule_tokens, ..tokens)
	guard: []Rule_Token
	for token, index in tokens do if token.kind == .Word && token.text == "when" {
		resize(&rule_tokens, index)
		guard = tokens[index + 1:]
		break
	}
	parts := load_rule(loader, kind, rule_tokens, key_start, key_end, "", true)
	if len(parts) == 0 || parts[0].kind != .Head {
		loader_error(loader, key_start, key_end, "another way to write `%s` starts with `first`, the item it continues from", KIND_NAMES[kind])
		return
	}
	alternate := Alternate{kind = kind, name = strings.clone(name, loader.arena), parts = parts, not_imported = not_imported}
	if guard != nil {
		fields := FIELDS[kind]
		alternate.prints = true
		alternate.guards = make([dynamic]Guard, loader.arena)
		if len(guard) < 2 {
			loader_error(loader, key_start, key_end, "`when` is followed by a field and the kinds it must hold, like `when first call`")
			return
		}
		// `when first id call function id`: a field, its kinds, and another field and its kinds
		for token in guard {
			if token.kind != .Word {
				loader_error(loader, token.start, token.end, "`%s` is not a field or a kind", token.text)
				return
			}
			held, is_kind := kind_by_name(token.text)
			if !is_kind {
				field := i8(-2)
				if token.text == "first" do field = -1
				else do for candidate in fields do if candidate.name == token.text && candidate.kind == .Child do field = i8(candidate.slot)
				if field == -2 {
					loader_error(loader, token.start, token.end, "`%s` is not `first`, a child of `%s` or a kind", token.text, KIND_NAMES[kind])
					return
				}
				append(&alternate.guards, Guard{field = field})
			} else if len(alternate.guards) == 0 {
				loader_error(loader, token.start, token.end, "`when` starts with a field: `first` or a child of `%s`", KIND_NAMES[kind])
				return
			} else {
				alternate.guards[len(alternate.guards) - 1].kinds += {held}
			}
		}
	}
	append(&loader.syntax.alternates, alternate)
	loader.syntax.has_alternate += {kind}
}

all_words :: proc(text: string) -> bool {
	for character in transmute([]u8)text do if !is_word(character) do return false
	return true
}

tokenize_rule :: proc(loader: ^Syntax_Loader, start, end: int) -> (tokens: [dynamic]Rule_Token, ok: bool) {
	tokens = make([dynamic]Rule_Token, 0, 16, loader.temporary)
	source := loader.source
	for position := start; position < end; {
		character := source[position]
		switch {
		case character == ' ' || character == '\t':
			position += 1
		case character == '\'':
			// 'literal', with \' and \\
			builder := strings.builder_make(loader.arena)
			cursor := position + 1
			closed := false
			for cursor < end {
				if source[cursor] == '\'' {closed = true; break}
				if source[cursor] == '\\' && cursor + 1 < end && (source[cursor + 1] == '\'' || source[cursor + 1] == '\\') do cursor += 1
				strings.write_byte(&builder, source[cursor])
				cursor += 1
			}
			if !closed {
				loader_error(loader, position, end, "this literal has no closing `'`")
				return tokens, false
			}
			append(&tokens, Rule_Token{.Literal, strings.to_string(builder), position, cursor + 1})
			position = cursor + 1
		case is_word(character):
			word_end := position
			for word_end < end && is_word(source[word_end]) do word_end += 1
			append(&tokens, Rule_Token{.Word, source[position:word_end], position, word_end})
			position = word_end
		case strings.index_byte(":*!|+[]", character) >= 0:
			kind: Rule_Token_Kind
			switch character {
			case ':': kind = .Colon
			case '*': kind = .Star
			case '!': kind = .Bang
			case '|': kind = .Bar
			case '+': kind = .Plus
			case '[': kind = .Open_Bracket
			case ']': kind = .Close_Bracket
			}
			append(&tokens, Rule_Token{kind, source[position:position + 1], position, position + 1})
			position += 1
		case:
			loader_error(loader, position, position + 1, "unexpected `%c`: literal text goes in single quotes, like '%c'", character, character)
			return tokens, false
		}
	}
	return tokens, true
}

// The suffixes after a field in a rule: `:string` `:escaped` `:number`, `*separator` `+separator`, `!kind`, `|'empty'`.
// `position` is the field's token on the way in and the last token of its suffixes on the way out
load_suffixes :: proc(loader: ^Syntax_Loader, tokens: []Rule_Token, position: ^int, field: Field, part: ^Syntax_Part) -> (has_separator: bool) {
	index := position^
	defer position^ = index
	suffixes: for index + 1 < len(tokens) {
		suffix := tokens[index + 1]
		if suffix.kind == .Word || suffix.kind == .Literal || suffix.kind == .Open_Bracket || suffix.kind == .Close_Bracket do break
		index += 1
		if index + 1 >= len(tokens) {
			loader_error(loader, suffix.start, suffix.end, "`%s` needs something after it", suffix.text)
			break
		}
		argument := tokens[index + 1]
		index += 1
		#partial switch suffix.kind {
		case .Colon:
			format, known := Syntax_Part_Kind.Name, true
			switch argument.text {
			case "word":    format = .Name
			case "string":  format = .Quoted
			case "char":    format = .Char
			case "escaped": format = .Escaped
			case "number":  format = .Number
			case "float":   format = .Float
			case:           known = false
			}
			if field.kind != .Atom || argument.kind != .Word || !known {
				loader_error(loader, suffix.start, argument.end, "`:word`, `:string`, `:escaped`, `:number` and `:float` go after a name or text field")
				continue suffixes
			}
			part.kind = format
		case .Star, .Plus:
			if field.kind != .List {
				loader_error(loader, suffix.start, argument.end, "`%s` goes after a list field", suffix.text)
				continue suffixes
			}
			part.before = suffix.kind == .Plus
			if argument.kind == .Word && argument.text == "line" {
				part.text = "\n"
			} else if argument.kind == .Literal {
				part.text = argument.text
				// `fields*','line`: one item to a line, each followed by its comma
				if index + 1 < len(tokens) && tokens[index + 1].kind == .Word && tokens[index + 1].text == "line" {
					part.wrap = true
					part.text = strings.trim_right_space(argument.text)
					index += 1
				}
			} else {
				loader_error(loader, argument.start, argument.end, "a separator is a literal like ', ' or `line`")
				continue suffixes
			}
			has_separator = true
		case .Bang:
			excluded, known := kind_by_name(argument.text)
			if field.kind == .Atom || argument.kind != .Word || !known || excluded not_in field.allow {
				loader_error(loader, suffix.start, argument.end, "`!kind` goes after a field that can hold that kind")
				continue suffixes
			}
			part.bare -= {excluded}
		case .Bar:
			if field.kind != .List || argument.kind != .Literal {
				loader_error(loader, suffix.start, argument.end, "`|'text'` goes after a list field: the text that stands for an empty list")
				continue suffixes
			}
			part.empty = argument.text
		}
	}
	return has_separator
}

// `implied` is the name of a directive whose rule spells it out, so the rule doesn't use the `name` field
// `alternate` is another way to write a kind: it also has `first` and `rest`, the first item of the kind's list and the others
load_rule :: proc(loader: ^Syntax_Loader, kind: Node_Kind, tokens: [dynamic]Rule_Token, key_start, key_end: int, implied := "", alternate := false) -> []Syntax_Part {
	parts := make([dynamic]Syntax_Part, loader.arena)
	fields := FIELDS[kind]
	uses: [4]int
	head_uses, tail_uses := 0, 0
	// the Optional parts of the [ ] groups we're inside, innermost last
	groups := make([dynamic]int, 0, 4, loader.temporary)
	for index := 0; index < len(tokens); index += 1 {
		token := tokens[index]
		#partial switch token.kind {
		case .Literal:
			if token.text == "" {
				loader_error(loader, token.start, token.end, "empty literal")
				continue
			}
			if joined := len(token.text) > 1 && token.text[len(token.text) - 1] == '~' && is_word(token.text[len(token.text) - 2]); joined {
				append(&parts, Syntax_Part{kind = .Literal, text = token.text[:len(token.text) - 1], joined = true})
			} else do append(&parts, Syntax_Part{kind = .Literal, text = token.text})
			continue
		case .Open_Bracket:
			append(&groups, len(parts))
			append(&parts, Syntax_Part{kind = .Optional})
			continue
		case .Close_Bracket:
			if len(groups) == 0 {
				loader_error(loader, token.start, token.end, "`]` without a `[`")
				continue
			}
			start := pop(&groups)
			parts[start].length = u8(len(parts) - start - 1)
			// it's printed when one of its fields is set: without any, it would never be
			if parts[start].present == 0 do loader_error(loader, token.start, token.end, "a [ ] group needs a field that can be absent, like `otherwise` or `result`")
			continue
		case .Word:
		case:
			loader_error(loader, token.start, token.end, "`%s` must follow a field name", token.text)
			continue
		}

		// `[result ' ' else 'void ']`: what to write when the group's fields are absent
		if token.text == "else" && len(groups) > 0 {
			group := &parts[groups[len(groups) - 1]]
			if index + 2 >= len(tokens) || tokens[index + 1].kind != .Literal || tokens[index + 2].kind != .Close_Bracket {
				loader_error(loader, token.start, token.end, "`else` ends a group: `[' -> ' result else ' ']`")
				continue
			}
			group.text = tokens[index + 1].text
			index += 1
			continue
		}

		switch token.text {
		case "indent":  append(&parts, Syntax_Part{kind = .Indent}); continue
		case "dedent":  append(&parts, Syntax_Part{kind = .Dedent}); continue
		case "newline": append(&parts, Syntax_Part{kind = .Newline}); continue
		case "softline": append(&parts, Syntax_Part{kind = .Newline, soft = true}); continue
		}

		field_index := -1
		list_role := ""
		if alternate && (token.text == "first" || token.text == "rest") {
			for field, candidate in fields do if field.kind == .List {field_index = candidate; break}
			list_role = token.text
			if field_index < 0 {
				loader_error(loader, token.start, token.end, "`%s` has no list, so there is no `%s`", KIND_NAMES[kind], token.text)
				continue
			}
			if list_role == "first" do head_uses += 1
			else do tail_uses += 1
		} else {
			for field, candidate in fields do if field.name == token.text do field_index = candidate
		}
		if field_index < 0 {
			names := make([dynamic]string, 0, len(fields), loader.temporary)
			for field in fields do append(&names, field.name)
			loader_error(loader, token.start, token.end, "`%s` has no field `%s`; its fields are %s", KIND_NAMES[kind], token.text, strings.join(names[:], ", ", loader.temporary))
			// its suffixes belong to it: one mistake, one error
			for index + 2 < len(tokens) && tokens[index + 1].kind != .Word && tokens[index + 1].kind != .Literal do index += 2
			continue
		}
		field := fields[field_index]
		uses[field_index] += 1
		if field.optional && len(groups) == 0 {
			loader_error(loader, token.start, token.end, "`%s` can be absent: put it inside [ ], like `[' ' %s]`", field.name, field.name)
		} else if !field.optional && field.kind != .List && len(groups) > 0 {
			loader_error(loader, token.start, token.end, "`%s` is always there, so it can't go inside [ ]", field.name)
		}
		for group in groups do parts[group].present |= field.kind == .Atom ? PRESENT_ATOM : 1 << field.slot
		part: Syntax_Part
		switch field.kind {
		case .Atom:  part = {kind = .Name}
		case .Child: part = {kind = .Slot, slot = field.slot, allow = field.allow, bare = field.allow}
		case .List:  part = {kind = .SlotList, slot = field.slot, allow = field.allow, bare = field.allow}
		}

		has_separator := load_suffixes(loader, tokens[:], &index, field, &part)
		switch {
		case list_role == "first":
			if has_separator do loader_error(loader, token.start, token.end, "`first` is one item: it has no separator")
			part.kind = .Head
		case list_role == "rest":
			if !has_separator do loader_error(loader, token.start, token.end, "`rest` is a list: give it a separator, like `rest*', '`")
			part.kind = .Tail
		case field.kind == .List && !has_separator:
			loader_error(loader, token.start, token.end, "`%s` is a list: give it a separator, like `%s*', '` or `%s*line`", field.name, field.name, field.name)
		}
		append(&parts, part)
	}
	if len(groups) > 0 do loader_error(loader, key_start, key_end, "a `[` in the `%s` rule has no `]`", KIND_NAMES[kind])
	if len(parts) > 0 && parts[0].kind == .Optional && parts[0].text == "" && kind in EXPRESSION {
		loader_error(loader, key_start, key_end, "an expression rule can't start with [ ]")
	}

	for field, field_index in fields {
		if implied != "" && field.name == "name" {
			if uses[field_index] > 0 do loader_error(loader, key_start, key_end, "the rule for `%s` writes its name itself: leave out `name`", implied)
			continue
		}
		// a directive that takes no arguments (#macro, #meta) needs no place for them
		if implied != "" && field.name == "arguments" && find_directive(implied).most == 0 && uses[field_index] == 0 do continue
		if alternate && field.kind == .List {
			if head_uses != 1 || tail_uses != 1 do loader_error(loader, key_start, key_end, "an alternate rule for `%s` uses `first` and `rest` once each, or part of the list would be lost", KIND_NAMES[kind])
			continue
		}
		switch {
		case uses[field_index] == 0:
			loader_error(loader, key_start, key_end, "the `%s` rule doesn't use `%s`: every field must appear once, or it would be lost", KIND_NAMES[kind], field.name)
		case uses[field_index] > 1:
			loader_error(loader, key_start, key_end, "the `%s` rule uses `%s` more than once", KIND_NAMES[kind], field.name)
		}
	}
	return parts[:]
}

// ---- registry ----

// every loaded syntax. Registering one with a name that's taken replaces the old one,
// so a user's file overrides a built-in
syntaxes: [dynamic]^Syntax

@(init)
load_builtin_syntaxes :: proc "contextless" () {
	context = runtime.default_context()
	syntaxes = make([dynamic]^Syntax, long_lived_allocator())
	// the tree form first: the others fall back to it for kinds they don't spell. Then the syntaxes
	// that stand alone, and last the ones that extend another
	for pass in 0 ..< 3 {
		for file in #load_directory("../syntaxes") {
			if !strings.has_suffix(file.name, ".syntax") do continue
			_, _, _, extends := find_extends(string(file.data))
			if (file.name == "func.syntax" ? 0 : extends ? 2 : 1) != pass do continue
			// not the scratch arena: loading takes scratch space too and gives it back on return,
			// which would take diagnostics allocated there with it
			syntax, diagnostics := new_syntax(string(file.data), context.temp_allocator)
			if len(diagnostics) > 0 do fmt.panicf("built-in syntax %s: %s", file.name, diagnostic_message(diagnostics[0], context.temp_allocator))
			register_syntax(syntax)
		}
	}
}

// nil and the diagnostics (in `allocator`) if the text has errors
new_syntax :: proc(text: string, allocator := context.temp_allocator) -> (^Syntax, [dynamic]Diagnostic) {
	zone(.Load_Syntax)
	syntax := new(Syntax, long_lived_allocator())
	diagnostics := load_syntax(syntax, text, allocator)
	if len(diagnostics) > 0 {
		syntax_destroy(syntax)
		return nil, diagnostics
	}
	return syntax, diagnostics
}

syntax_destroy :: proc(syntax: ^Syntax) {
	virtual.arena_destroy(&syntax.arena)
	free(syntax, long_lived_allocator())
}

register_syntax :: proc(syntax: ^Syntax) {
	for &existing in syntaxes {
		if existing.name == syntax.name {
			syntax_destroy(existing)
			existing = syntax
			return
		}
	}
	append(&syntaxes, syntax)
}

find_syntax :: proc(name: string) -> ^Syntax {
	for syntax in syntaxes do if syntax.name == name do return syntax
	return nil
}

// the syntax whose extension ends the path, longest first: hello.func.fpy is a python view
find_syntax_for_path :: proc(path: string) -> ^Syntax {
	best: ^Syntax
	for syntax in syntaxes {
		if strings.has_suffix(path, syntax.extension) && (best == nil || len(syntax.extension) > len(best.extension)) do best = syntax
	}
	return best
}

