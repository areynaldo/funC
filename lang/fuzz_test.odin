// Fuzzing: real programs, in every syntax, damaged in random ways, then fed to the parser, the
// printer and the checker. Whatever the input, they must finish within a fixed budget, report
// positions inside the source, and agree with themselves.
//
//   odin test lang                                        a short run, same inputs every time
//   odin test lang -define:FUZZ_ITERATIONS=5000 -define:FUZZ_SEED=7    a long one, another sequence
//
// A failure prints the seed and the input that caused it, so it can be replayed and kept as a test.
package lang

import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

FUZZ_ITERATIONS :: #config(FUZZ_ITERATIONS, 6) // damaged inputs per program and syntax
FUZZ_SEED :: #config(FUZZ_SEED, 1)

// What one input may cost, whatever it holds. Real programs take about a millisecond.
FUZZ_TIME_LIMIT :: 250 * time.Millisecond

FUZZ_CORPUS := [?]string {
	#load("../examples/fib.func", string),
	#load("../examples/fizzbuzz.func", string),
	#load("../examples/showcase.func", string),
	#load("../examples/types.func", string),
	#load("../examples/zoo.func", string),
	#load("../examples/flappy/flappy.fodin", string),
}

// scraps that tend to break parsers: unbalanced brackets, odd quotes, long runs of one byte
FUZZ_SCRAPS := [?]string {
	"(", ")", "{", "}", "[", "]", "\"", "'", "`", "\\", "//", "/*", "#", "$", "::", ":=", "->", "...",
	"\n", "\t", "\r\n", "    ", "\x00", "\xff", "0x", "1e", "1.", "999999999999999999999", "((((((((((", "{{{{{{{{{{", "\n\n\n\n\n",
}

// xorshift64*: the same numbers for the same seed, on every machine, and nothing to import
Fuzz_Random :: struct {
	state: u64,
}

// different seeds and different tests start from different states, and never from 0
fuzz_start :: proc(salt: u64) -> u64 {
	seed := u64(FUZZ_SEED)
	return seed * salt + 1
}

fuzz_next :: proc(random: ^Fuzz_Random) -> u64 {
	random.state ~= random.state >> 12
	random.state ~= random.state << 25
	random.state ~= random.state >> 27
	return random.state * 0x2545F4914F6CDD1D
}

fuzz_below :: proc(random: ^Fuzz_Random, limit: int) -> int {
	return limit <= 0 ? 0 : int(fuzz_next(random) % u64(limit))
}

// the word or number around `at`, and where it starts
fuzz_word_at :: proc(text: string, at: int) -> (word: string, start: int) {
	is_part :: proc(character: u8) -> bool {return is_word(character) || character == '.'}
	start = min(at, len(text))
	for start > 0 && is_part(text[start - 1]) do start -= 1
	end := start
	for end < len(text) && is_part(text[end]) do end += 1
	return text[start:end], start
}

// One word or number swapped for another of its kind from the same text. The program usually stays
// valid in syntax, so this reaches what only a parsed program reaches: the checker, the printer, a second parse
fuzz_swap_word :: proc(random: ^Fuzz_Random, syntax: ^Syntax, text: string, allocator := context.temp_allocator) -> string {
	for _ in 0 ..< 20 { // most places aren't a word: look again
		target, start := fuzz_word_at(text, fuzz_below(random, len(text)))
		replacement, _ := fuzz_word_at(text, fuzz_below(random, len(text)))
		if target == "" || replacement == "" do continue
		// a number for a number, a name for a name, and never a word the syntax writes itself
		is_number := target[0] >= '0' && target[0] <= '9'
		if is_number != (replacement[0] >= '0' && replacement[0] <= '9') do continue
		if !is_number && (target in syntax.reserved || replacement in syntax.reserved) do continue
		return strings.concatenate({text[:start], replacement, text[start + len(target):]}, allocator)
	}
	return text
}

// the text with one to three random changes
fuzz_damage :: proc(random: ^Fuzz_Random, text: string, allocator := context.temp_allocator) -> string {
	result := strings.clone(text, allocator)
	for _ in 0 ..< 1 + fuzz_below(random, 3) {
		at := fuzz_below(random, len(result))
		length := min(1 + fuzz_below(random, 24), len(result) - at)
		switch fuzz_below(random, 6) {
		case 0: // a different byte
			if len(result) > 0 do result = strings.concatenate({result[:at], string([]u8{u8(fuzz_next(random))}), result[at + 1:]}, allocator)
		case 1: // a piece gone
			result = strings.concatenate({result[:at], result[at + length:]}, allocator)
		case 2: // a piece twice
			result = strings.concatenate({result[:at + length], result[at:]}, allocator)
		case 3: // a scrap
			result = strings.concatenate({result[:at], FUZZ_SCRAPS[fuzz_below(random, len(FUZZ_SCRAPS))], result[at:]}, allocator)
		case 4: // cut short
			result = result[:at]
		case 5: // a piece moved somewhere else
			target := fuzz_below(random, len(result) - length + 1)
			piece := result[at:at + length]
			rest := strings.concatenate({result[:at], result[at + length:]}, allocator)
			result = strings.concatenate({rest[:target], piece, rest[target:]}, allocator)
		}
	}
	return result
}

fuzz_failure_path :: proc() -> string {
	directory, _ := os.temp_directory(context.temp_allocator)
	path, _ := filepath.join({directory, "funC_fuzz_failure.txt"}, context.temp_allocator)
	return path
}

// The memory of failed rules is only a shortcut: with it or without it, the same tree and the same
// diagnostics. Inputs where parsing without it would take too long are left to the memo alone.
fuzz_same_with_memo :: proc(t: ^testing.T, syntax: ^Syntax, input: string, seed: u64, label: string) -> (ok: bool) {
	plain, memoized: Tree
	tree_init(&plain)
	tree_init(&memoized)
	defer tree_destroy(&plain)
	defer tree_destroy(&memoized)
	plain.no_memo = true
	_, plain_diagnostics := parse(&plain, syntax, input)
	if plain.stats.rule_attempts > FUZZ_UNMEMOIZED_LIMIT do return true
	_, memo_diagnostics := parse(&memoized, syntax, input)
	same := len(plain_diagnostics) == len(memo_diagnostics) && len(plain.nodes) == len(memoized.nodes)
	if same do for index in 0 ..< len(plain_diagnostics) {
		a, b := plain_diagnostics[index], memo_diagnostics[index]
		same &&= a.start == b.start && a.end == b.end && a.code == b.code && diagnostic_message(a, context.temp_allocator) == diagnostic_message(b, context.temp_allocator)
	}
	if !same {
		path := fuzz_failure_path()
		_ = os.write_entire_file(path, input)
		testing.expectf(t, false, "%s (seed %d): the memo changed the result (input in %s): %d diagnostics against %d, %d nodes against %d", label, seed, path, len(plain_diagnostics), len(memo_diagnostics), len(plain.nodes), len(memoized.nodes))
	}
	return same
}

FUZZ_UNMEMOIZED_LIMIT :: 50_000 // rule attempts: about 10 ms

// One input through everything. The first problem found is the one reported.
fuzz_parsed_clean: int // inputs that survived the damage and went through the deeper checks

fuzz_one :: proc(t: ^testing.T, tree: ^Tree, syntax: ^Syntax, input: string, seed: u64, label: string) -> (ok: bool) {
	defer if !ok {
		path := fuzz_failure_path()
		if os.write_entire_file(path, input) == nil do log.infof("%s: the input that failed is in %s (%s syntax)", label, path, syntax.name)
	}
	if !fuzz_same_with_memo(t, syntax, input, seed, label) do return false
	started := time.now()
	tree_reset(tree)
	root, diagnostics := parse(tree, syntax, input)
	for diagnostic in diagnostics {
		if !testing.expectf(t, diagnostic.start <= diagnostic.end && int(diagnostic.end) <= len(input), "%s (seed %d): a diagnostic outside the source: %d..%d of %d bytes\n%q", label, seed, diagnostic.start, diagnostic.end, len(input), input) do return false
	}
	if len(diagnostics) == 0 && root != 0 {
		fuzz_parsed_clean += 1
		// a program that parsed can be checked, printed in every syntax, and printed again the same
		checked := make([dynamic]Diagnostic, context.temp_allocator)
		check(tree, root, &checked)
		render := render_tree(tree, syntax, root, context.temp_allocator)
		if !testing.expectf(t, len(render.runs) > 0 || len(render.text) == 0, "%s (seed %d): no runs for the printed text\n%q", label, seed, input) do return false
		printed := print_tree(tree, syntax, root, context.temp_allocator)
		again: Tree
		tree_init(&again)
		defer tree_destroy(&again)
		root_again, again_diagnostics := parse(&again, syntax, printed)
		if len(again_diagnostics) > 0 {
			testing.expectf(t, false, "%s (seed %d): printed text doesn't parse: %s\ninput %q\nprinted %q", label, seed, diagnostic_message(again_diagnostics[0]), input, printed)
			return false
		}
		printed_again := print_tree(&again, syntax, root_again, context.temp_allocator)
		if !testing.expectf(t, printed == printed_again, "%s (seed %d): printing is not stable\ninput %q\nfirst  %q\nsecond %q", label, seed, input, printed, printed_again) do return false
	}
	spent := time.since(started)
	return testing.expectf(t, spent < FUZZ_TIME_LIMIT, "%s (seed %d): took %v for %d bytes (limit %v)", label, seed, spent, len(input), FUZZ_TIME_LIMIT)
}

@(test)
fuzz_every_syntax :: proc(t: ^testing.T) {
	random := Fuzz_Random{state = fuzz_start(0x9E3779B97F4A7C15)}
	inputs, total_bytes := 0, 0
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	for program, program_index in FUZZ_CORPUS {
		source_syntax := program_index == len(FUZZ_CORPUS) - 1 ? find_syntax("odin") : find_syntax("func")
		source, allocated := strings.replace_all(program, "\r\n", "\n") // the same string, when there is nothing to replace
		defer if allocated do delete(source)
		original: Tree
		tree_init(&original)
		defer tree_destroy(&original)
		root, _ := parse(&original, source_syntax, source)
		for syntax in syntaxes {
			view := print_tree(&original, syntax, root) // not temporary: the temporary memory is freed after every input
			defer delete(view)
			for iteration in 0 ..< FUZZ_ITERATIONS {
				seed := random.state
				// every other input is a gentle change, and `swap_word` keeps most of them parsing
				input := iteration % 2 == 0 ? fuzz_swap_word(&random, syntax, view) : fuzz_damage(&random, view)
				label := strings.concatenate({syntax.name, " #", string_of_int(iteration)}, context.temp_allocator)
				if !fuzz_one(t, &tree, syntax, input, seed, label) do return
				free_all(context.temp_allocator)
				inputs += 1
				total_bytes += len(input)
			}
		}
	}
	log.infof("%d damaged programs, %d bytes, %d still parsed and were checked, printed and parsed again", inputs, total_bytes, fuzz_parsed_clean)
}

// random bytes, and random scraps, with no program underneath
@(test)
fuzz_noise :: proc(t: ^testing.T) {
	random := Fuzz_Random{state = fuzz_start(0xD1B54A32D192ED03)}
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	for syntax in syntaxes {
		for iteration in 0 ..< FUZZ_ITERATIONS {
			seed := random.state
			builder := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< fuzz_below(&random, 40) {
				if fuzz_below(&random, 3) == 0 {
					strings.write_byte(&builder, u8(fuzz_next(&random)))
				} else {
					strings.write_string(&builder, FUZZ_SCRAPS[fuzz_below(&random, len(FUZZ_SCRAPS))])
				}
			}
			if !fuzz_one(t, &tree, syntax, strings.to_string(builder), seed, syntax.name) do return
			free_all(context.temp_allocator)
		}
	}
}

// brackets and blocks nested far deeper than any program: it must fail or succeed, not run out of stack
@(test)
fuzz_deep_nesting :: proc(t: ^testing.T) {
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	for syntax in syntaxes {
		for depth in ([]int{10, 100, 1000, 5000}) {
			input := strings.concatenate({strings.repeat("(", depth, context.temp_allocator), "1", strings.repeat(")", depth, context.temp_allocator)}, context.temp_allocator)
			if !fuzz_one(t, &tree, syntax, input, 0, syntax.name) do return
			input = strings.repeat("{", depth, context.temp_allocator)
			if !fuzz_one(t, &tree, syntax, input, 0, syntax.name) do return
			free_all(context.temp_allocator)
		}
	}
}

@(private = "file")
string_of_int :: proc(value: int) -> string {
	buffer: [20]u8
	index := len(buffer)
	remaining := value
	for {
		index -= 1
		buffer[index] = u8('0' + remaining % 10)
		remaining /= 10
		if remaining == 0 do break
	}
	return strings.clone(string(buffer[index:]), context.temp_allocator)
}
