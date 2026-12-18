// "Did you mean": the closest of some names to one that wasn't found.
package lang

import "core:strings"

// how many single-character edits turn `a` into `b`
edit_distance :: proc(a, b: string) -> int {
	if len(a) == 0 do return len(b)
	if len(b) == 0 do return len(a)
	// two letters swapped (`itn` for `int`) count as one edit
	rows := make([][]int, len(a) + 1, context.temp_allocator)
	for row in 0 ..= len(a) {
		rows[row] = make([]int, len(b) + 1, context.temp_allocator)
		rows[row][0] = row
	}
	for column in 0 ..= len(b) do rows[0][column] = column
	for row in 1 ..= len(a) {
		for column in 1 ..= len(b) {
			cost := a[row - 1] == b[column - 1] ? 0 : 1
			rows[row][column] = min(rows[row - 1][column] + 1, rows[row][column - 1] + 1, rows[row - 1][column - 1] + cost)
			if row > 1 && column > 1 && a[row - 1] == b[column - 2] && a[row - 2] == b[column - 1] {
				rows[row][column] = min(rows[row][column], rows[row - 2][column - 2] + 1)
			}
		}
	}
	return rows[len(a)][len(b)]
}

// the candidate nearest to `name`, when it's near enough to be a typo: about a third of the name may differ,
// and a name that differs only in case is always the one meant
closest_name :: proc(name: string, candidates: []string) -> (best: string, found: bool) {
	limit := max(1, len(name) / 3)
	best_distance := limit + 1
	for candidate in candidates {
		if candidate == name || candidate == "" do continue
		distance := strings.equal_fold(candidate, name) ? 0 : edit_distance(name, candidate)
		if distance < best_distance {
			best, best_distance, found = candidate, distance, true
		}
	}
	return
}

// an unknown type, with the closest type that is known
unknown_type :: proc(checker: ^Checker, node: Node_Id, name: string) {
	diagnostic := report(checker, .Unknown_Type, node, name)
	diagnostic.label = "not a type"
	candidates := make([dynamic]string, checker.temporary)
	for symbol, index in checker.symbols do if symbol.kind == .Type_Name && is_visible(checker, index) do append(&candidates, atom_text(checker.tree, symbol.name))
	for primitive in Type_Kind.Bool ..= Type_Kind.Allocator do append(&candidates, PRIMITIVE_NAMES[primitive])
	if similar, found := closest_name(name, candidates[:]); found do diagnostic.help = note(checker, "a type with a similar name exists: `%s`", similar)
}
