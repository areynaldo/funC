package lang

import "core:strings"

// Comments are part of the tree, so every syntax can print them and none of them gets lost on the way.
// They belong to the items of a list with one item per line: declarations in a file, fields, members, statements.
// Where else a comment is written (inside an expression, after the last item of a block) it is still dropped.
//
// There are two kinds, told apart the way Go does it:
//   - a doc comment is the comment right above a declaration, a field or a member, with no blank line between
//   - a note is any other comment: prose that stands on its own, a comment above a statement, a section heading
// A note can be followed by a blank line (`gap`), and a note and a doc comment above the same item are
// always apart. A comment at the end of an item's line is its `trailing` comment.
Comment :: struct {
	note:     Atom, // lines joined by \n; COMMENT_BREAK stands for the blank line between two groups of lines
	doc:      Atom,
	trailing: Atom,
	gap:      bool, // a blank line between the note and what follows it
}

COMMENT_BREAK :: "\x0c"

// the items a doc comment can belong to, in a list that isn't a block of statements
DOCUMENTED :: DECLARATION + bit_set[Node_Kind]{.Parameter, .EnumMember}

// ---- parsing ----

// The comments around an item that was just parsed. `region_start` is where the text since the previous
// item (or the start of the list) begins. Returns whether a blank line comes before the item's comments
attach_comments :: proc(parser: ^Parser, part: ^Syntax_Part, item: Node_Id, region_start: int, drop_first: bool) -> (blank_before: bool) {
	node := &parser.tree.nodes[item]
	start := int(node.start)
	comment: Comment
	if region_start <= start {
		documented := node.kind in DOCUMENTED && !(.Return in part.allow)
		comment, blank_before = read_leading(parser, parser.source[region_start:start], drop_first, documented)
	}
	if node.kind != .Unparsed do comment.trailing = read_trailing(parser, int(node.end), part.text)
	if comment != {} {
		append(&parser.tree.comments, comment)
		node.comment = u32(len(parser.tree.comments) - 1)
	}
	return
}

// the comments before the first declaration of a file
attach_file_comment :: proc(parser: ^Parser, root: Node_Id) {
	start := int(parser.tree.nodes[root].start)
	comment, _ := read_leading(parser, parser.source[:start], false, false)
	if comment != {} {
		append(&parser.tree.comments, comment)
		parser.tree.nodes[root].comment = u32(len(parser.tree.comments) - 1)
	}
}

// Where the text before a list's first item starts. A rule may have skipped the comment lines on its way
// to the item (a `softline` before the list), so those are found again by walking back over comment-only and
// blank lines. If the list follows something on its line, the comments start on the next line
first_region_start :: proc(parser: ^Parser, position: int) -> int {
	source := parser.source
	line_start := position
	for line_start > 0 && source[line_start - 1] != '\n' do line_start -= 1
	if strings.trim_space(source[line_start:position]) != "" {
		newline := strings.index_byte(source[position:], '\n')
		return newline < 0 ? len(source) : position + newline + 1
	}
	prefix := parser.syntax.comment
	for line_start > 0 {
		previous_end := line_start - 1
		previous_start := previous_end
		for previous_start > 0 && source[previous_start - 1] != '\n' do previous_start -= 1
		line := strings.trim_space(source[previous_start:previous_end])
		if line != "" && !(prefix != "" && strings.has_prefix(line, prefix)) do break
		line_start = previous_start
	}
	return line_start
}

// `region` is the text between two items: the rest of the previous item's line (dropped, it is that
// item's trailing comment), then whole lines, then the indentation of this item
read_leading :: proc(parser: ^Parser, region: string, drop_first, documented: bool) -> (comment: Comment, blank_before: bool) {
	prefix := parser.syntax.comment
	text := region
	if drop_first {
		newline := strings.index_byte(text, '\n')
		if newline < 0 do return
		text = text[newline + 1:]
	}
	lines := make([dynamic]string, parser.temporary)
	seen, pending := false, false // a comment line was read; a blank line followed the last one
	for {
		newline := strings.index_byte(text, '\n')
		if newline < 0 do break
		piece := strings.trim_space(text[:newline])
		text = text[newline + 1:]
		if piece == "" {
			if seen do pending = true
			else do blank_before = true
		} else if prefix != "" && strings.has_prefix(piece, prefix) {
			if pending do append(&lines, COMMENT_BREAK)
			pending, seen = false, true
			body := piece[len(prefix):]
			if strings.has_prefix(body, " ") do body = body[1:]
			append(&lines, body)
		}
	}
	if !seen do return
	last_break := -1
	for line, index in lines do if line == COMMENT_BREAK do last_break = index
	atoms := &parser.tree.atoms
	if !pending && documented {
		comment.doc = intern(atoms, strings.join(lines[last_break + 1:], "\n", parser.temporary))
		if last_break > 0 do comment.note = intern(atoms, strings.join(lines[:last_break], "\n", parser.temporary))
	} else {
		comment.note = intern(atoms, strings.join(lines[:], "\n", parser.temporary))
		comment.gap = pending
	}
	return
}

// a comment after the item on its line, with at most the list's separator between them
read_trailing :: proc(parser: ^Parser, end: int, separator: string) -> Atom {
	prefix := parser.syntax.comment
	if prefix == "" || end >= len(parser.source) do return 0
	line := parser.source[end:]
	if newline := strings.index_byte(line, '\n'); newline >= 0 do line = line[:newline]
	at := strings.index(line, prefix)
	if at < 0 do return 0
	before := strings.trim_space(line[:at])
	if before != "" && before != strings.trim_space(separator) do return 0
	// an item that ends where its last child does would take that child's comment a second time
	if end + at == parser.claim do return 0
	parser.claim = end + at
	body := strings.trim_space(line[at + len(prefix):])
	return intern(&parser.tree.atoms, body)
}

// ---- printing ----

// The note and doc lines of a comment, each on a line of its own and indented like the item. The first line starts
// a new line only if `newline` says so (the caller may already be at the start of one). The caller ends the last line
print_leading :: proc(printer: ^Printer, comment: Comment, newline: bool) {
	first := newline
	print_lines :: proc(printer: ^Printer, text: string, first: ^bool) {
		rest := text
		for {
			line := rest
			more := false
			if cut := strings.index_byte(rest, '\n'); cut >= 0 do line, rest, more = rest[:cut], rest[cut + 1:], true
			if line == COMMENT_BREAK {
				strings.write_byte(&printer.output, '\n') // bare: a blank line has no indentation to trail
			} else {
				if first^ do print_newline(printer)
				first^ = true
				strings.write_string(&printer.output, printer.syntax.comment)
				if line != "" {
					strings.write_byte(&printer.output, ' ')
					strings.write_string(&printer.output, line)
				}
			}
			if !more do break
		}
	}
	if comment.note != 0 {
		print_lines(printer, atom_text(printer.tree, comment.note), &first)
		if comment.gap || comment.doc != 0 do strings.write_byte(&printer.output, '\n')
	}
	if comment.doc != 0 do print_lines(printer, atom_text(printer.tree, comment.doc), &first)
}

print_trailing :: proc(printer: ^Printer, index: u32) {
	trailing := printer.tree.comments[index].trailing
	if trailing == 0 do return
	strings.write_byte(&printer.output, ' ')
	strings.write_string(&printer.output, printer.syntax.comment)
	if text := atom_text(printer.tree, trailing); text != "" {
		strings.write_byte(&printer.output, ' ')
		strings.write_string(&printer.output, text)
	}
}
