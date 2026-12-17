#+build !js
// Fuzzing the whole way down: a program is damaged, and whatever still parses and checks must come out as C that a
// C compiler takes as strict C89. The front end has its own fuzzers (lang/fuzz_test.odin): this one is for the checker,
// the macros and the backend, which only ever see programs that parsed.
//
//   odin test backends/c89 -define:FUZZ_ITERATIONS=2000 -define:FUZZ_SEED=3 -define:FUZZ_COMPILES=40
package c89

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../../lang"

FUZZ_ITERATIONS :: #config(FUZZ_ITERATIONS, 40) // damaged inputs per program
FUZZ_SEED :: #config(FUZZ_SEED, 1)
FUZZ_COMPILES :: #config(FUZZ_COMPILES, 6) // how many of the C outputs go to a C compiler (a process each)
FUZZ_TIME_LIMIT :: 500 * time.Millisecond

FUZZ_PROGRAMS := [?]string {
	#load("../../examples/fib.func", string),
	#load("../../examples/fizzbuzz.func", string),
	#load("../../examples/showcase.func", string),
	#load("../../examples/types.func", string),
	#load("../../examples/zoo.func", string),
}

fuzz_state: u64

fuzz_below :: proc(limit: int) -> int {
	fuzz_state ~= fuzz_state >> 12
	fuzz_state ~= fuzz_state << 25
	fuzz_state ~= fuzz_state >> 27
	return limit <= 0 ? 0 : int((fuzz_state * 0x2545F4914F6CDD1D) % u64(limit))
}

is_part :: proc(character: u8) -> bool {
	return character == '_' || character == '.' || (character >= '0' && character <= '9') || (character | 32 >= 'a' && character | 32 <= 'z')
}

// the word or number around `at`
word_at :: proc(text: string, at: int) -> (word: string, start: int) {
	start = min(at, len(text))
	for start > 0 && is_part(text[start - 1]) do start -= 1
	end := start
	for end < len(text) && is_part(text[end]) do end += 1
	return text[start:end], start
}

// a name for a name, a number for a number, from the same program: usually still a program, and often a wrong one
damage :: proc(text: string) -> string {
	result := text
	for _ in 0 ..< 1 + fuzz_below(3) {
		for _ in 0 ..< 30 {
			target, start := word_at(result, fuzz_below(len(result)))
			replacement, _ := word_at(result, fuzz_below(len(result)))
			if target == "" || replacement == "" || target == replacement do continue
			if (target[0] >= '0' && target[0] <= '9') != (replacement[0] >= '0' && replacement[0] <= '9') do continue
			result = strings.concatenate({result[:start], replacement, result[start + len(target):]}, context.temp_allocator)
			break
		}
	}
	return result
}

// a C compiler that only reads: the output has to be strict C89
compiles :: proc(t: ^testing.T, c_source: string, input: string) -> (found: bool) {
	directory, directory_error := os.temp_directory(context.temp_allocator)
	if directory_error != nil do return
	path := fmt.tprintf("%s/funC_fuzz.c", directory)
	if os.write_entire_file(path, c_source) != nil do return
	defer os.remove(path)
	defer os.remove(fmt.tprintf("%s/funC_fuzz.o", directory))
	for compiler in ([?][]string{{"zig", "cc"}, {"cc"}, {"gcc"}, {"clang"}}) {
		command := make([dynamic]string, context.temp_allocator)
		append(&command, ..compiler)
		append(&command, "-std=c89", "-pedantic", "-Wall", "-Wextra", "-Werror", "-c", path, "-o", fmt.tprintf("%s/funC_fuzz.o", directory))
		state, _, errors, launch_error := os.process_exec({command = command[:]}, context.temp_allocator)
		if launch_error != nil do continue
		if !testing.expectf(t, state.exit_code == 0, "a program that checked gave C that doesn't compile:\n%s\ninput:\n%s", string(errors), input) {
			failure := fmt.tprintf("%s/funC_fuzz_failure.func", directory)
			_ = os.write_entire_file(failure, input)
			log.infof("the input is in %s", failure)
		}
		return true
	}
	return
}

@(test)
fuzz_pipeline :: proc(t: ^testing.T) {
	seed := u64(FUZZ_SEED)
	fuzz_state = seed * 0x9E3779B97F4A7C15 + 1
	odin := lang.find_syntax("odin")
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	checked, generated, compiled := 0, 0, 0
	for program, program_index in FUZZ_PROGRAMS {
		source, _ := strings.replace_all(program, "\r\n", "\n", context.temp_allocator)
		original: lang.Tree
		lang.tree_init(&original)
		defer lang.tree_destroy(&original)
		root, _ := lang.parse(&original, lang.find_syntax("func"), source)
		view := lang.print_tree(&original, odin, root) // kept: the temporary memory is freed after every input
		defer delete(view)
		for iteration in 0 ..< FUZZ_ITERATIONS {
			input := damage(view)
			started := time.now()
			lang.tree_reset(&tree)
			c_source: string
			parsed, diagnostics := lang.parse(&tree, odin, input)
			if len(diagnostics) == 0 && parsed != 0 {
				project: lang.Project
				parsed = lang.resolve_packages(&tree, parsed, &project, &diagnostics)
				if len(diagnostics) == 0 do parsed = lang.expand_macros(&tree, parsed, &diagnostics)
				if len(diagnostics) == 0 do lang.check(&tree, parsed, &diagnostics)
				checked += 1
				if len(diagnostics) == 0 {
					c_source = generate(&tree, parsed, &diagnostics, context.temp_allocator)
					generated += 1
					if len(diagnostics) > 0 do testing.expectf(t, false, "program %d #%d: the backend reported on a program that checked: %s\n%s", program_index, iteration, lang.diagnostic_message(diagnostics[0], context.temp_allocator), input)
				}
			}
			spent := time.since(started)
			testing.expectf(t, spent < FUZZ_TIME_LIMIT, "program %d #%d: took %v\n%s", program_index, iteration, spent, input)
			// the C compiler takes its own time: outside the measure
			if c_source != "" && len(diagnostics) == 0 && compiled < FUZZ_COMPILES && !strings.contains(input, "#foreign") {
				if compiles(t, c_source, input) do compiled += 1
			}
			free_all(context.temp_allocator)
		}
	}
	log.infof("%d inputs parsed and went on to the checker, %d came out as C, %d of them were built with a C compiler", checked, generated, compiled)
}
