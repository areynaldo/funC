// Hard limits, in the way of TigerBeetle's "put a limit on everything": numbers a change must not
// break. They count rule attempts and nodes, which are the same on every machine, so they can be
// exact. The limits sit about 25% over what the programs cost today. Going over one is a decision,
// not an accident: find what got slower, or raise the limit in the same change and say why.
package lang

import "core:strings"
import "core:testing"
import "core:time"

// Attempts to parse a program, per 100 nodes it comes to, in each syntax. Measured with the
// programs in FUZZ_CORPUS; the `func` syntax writes every kind by name, so it tries the most.
PARSE_ATTEMPTS_PER_100_NODES :: 1300 // measured: 470 to 1060, the highest being Haskell on a 37-node program
PARSE_ATTEMPTS_PER_100_NODES_FUNC :: 2500 // measured: 1610 to 1960

// The same, for a program with a mistake in it: the second pass reports it, and the memo of failed
// rules keeps that from going exponential with the nesting. The test input (testdata/memo_cliff.lisp)
// took 3.3 million attempts before the memo.
PARSE_ATTEMPTS_WITH_MISTAKE :: 40_000

// What a whole parse may take, in the time of a debug build on a slow machine. This is only a net
// for the case where attempts stay the same and each one got slow: the real limit is the attempts.
PARSE_TIME_LIMIT :: 100 * time.Millisecond

MEMO_CLIFF :: #load("testdata/memo_cliff.lisp", string)

@(test)
budget_parse_attempts :: proc(t: ^testing.T) {
	for program, index in FUZZ_CORPUS {
		source, allocated := strings.replace_all(program, "\r\n", "\n")
		defer if allocated do delete(source)
		original: Tree
		tree_init(&original)
		defer tree_destroy(&original)
		root, _ := parse(&original, index == len(FUZZ_CORPUS) - 1 ? find_syntax("odin") : find_syntax("func"), source)
		for syntax in syntaxes {
			view := print_tree(&original, syntax, root)
			defer delete(view)
			tree: Tree
			tree_init(&tree)
			defer tree_destroy(&tree)
			started := time.now()
			_, diagnostics := parse(&tree, syntax, view)
			spent := time.since(started)
			testing.expectf(t, len(diagnostics) == 0, "program %d in %s doesn't parse", index, syntax.name)
			testing.expectf(t, !tree.stats.reran, "program %d in %s was parsed twice", index, syntax.name)
			limit := (syntax.name == "func" ? PARSE_ATTEMPTS_PER_100_NODES_FUNC : PARSE_ATTEMPTS_PER_100_NODES) * len(tree.nodes) / 100
			testing.expectf(t, tree.stats.rule_attempts <= limit, "program %d in %s: %d rule attempts for %d nodes, over the limit of %d", index, syntax.name, tree.stats.rule_attempts, len(tree.nodes), limit)
			testing.expectf(t, spent < PARSE_TIME_LIMIT, "program %d in %s: parsing took %v", index, syntax.name, spent)
		}
	}
}

@(test)
budget_parse_with_a_mistake :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	_, diagnostics := parse(&tree, find_syntax("lisp"), MEMO_CLIFF)
	testing.expect_value(t, len(diagnostics), 1)
	testing.expect(t, tree.stats.reran)
	testing.expectf(t, tree.stats.rule_attempts <= PARSE_ATTEMPTS_WITH_MISTAKE, "%d rule attempts, over the limit of %d", tree.stats.rule_attempts, PARSE_ATTEMPTS_WITH_MISTAKE)
	// the mistake is where it always was: a statement in a place that only takes expressions
	if len(diagnostics) > 0 do testing.expect_value(t, diagnostics[0].start, 5104)
}
