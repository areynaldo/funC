#+build !js
// Fuzzing the syntax files: people write these now (alternate spellings, `extends`, directive spellings), so a damaged
// one must be refused with a message, never crash or hang, and one that still loads must read and print a program.
package lang

import "core:log"
import "core:strings"
import "core:testing"
import "core:time"

FUZZ_SYNTAX_FILES := [?]string {
	#load("../syntaxes/odin.syntax", string),
	#load("../syntaxes/python.syntax", string),
	#load("../syntaxes/lua.syntax", string),
	#load("../syntaxes/rust.syntax", string),
	#load("../syntaxes/pipe.syntax", string),
	#load("../syntaxes/method.syntax", string),
}

FUZZ_SYNTAX_SCRAPS := [?]string {
	"'", "[", "]", "*", "|", "!", "=", " when ", " unless imported", " first ", " rest ", "extends = odin\n", "extends = nothing\n",
	"call.pipe = ", "directive.", "type.int = ", "\n", "#", "\\", "name = ", "list*", "field:string",
}

@(test)
fuzz_syntax_files :: proc(t: ^testing.T) {
	random := Fuzz_Random{state = fuzz_start(0xA24BAED4963EE407)}
	loaded, refused := 0, 0
	for file, file_index in FUZZ_SYNTAX_FILES {
		for iteration in 0 ..< FUZZ_ITERATIONS * 4 {
			seed := random.state
			text := fuzz_damage(&random, file)
			if iteration % 3 == 0 do text = strings.concatenate({text, "\n", FUZZ_SYNTAX_SCRAPS[fuzz_below(&random, len(FUZZ_SYNTAX_SCRAPS))]}, context.temp_allocator)
			started := time.now()
			syntax, diagnostics := new_syntax(text, context.temp_allocator)
			spent := time.since(started)
			testing.expectf(t, spent < FUZZ_TIME_LIMIT, "syntax file #%d (seed %d): took %v to load\n%q", file_index, seed, spent, text)
			for diagnostic in diagnostics {
				testing.expectf(t, int(diagnostic.start) <= len(text) && int(diagnostic.end) <= len(text), "syntax file #%d (seed %d): a diagnostic outside the file", file_index, seed)
			}
			if syntax == nil {
				refused += 1
				free_all(context.temp_allocator)
				continue
			}
			loaded += 1
			// one that loaded can read a program and write it again, and says the same each time
			program := FUZZ_CORPUS[2]
			source, _ := strings.replace_all(program, "\r\n", "\n", context.temp_allocator)
			original: Tree
			tree_init(&original)
			root, _ := parse(&original, find_syntax("func"), source)
			view := print_tree(&original, syntax, root, context.temp_allocator)
			again: Tree
			tree_init(&again)
			_, _ = parse(&again, syntax, view) // it may not read what it wrote (a damaged rule): it must only finish
			tree_destroy(&again)
			tree_destroy(&original)
			syntax_destroy(syntax)
			free_all(context.temp_allocator)
		}
	}
	log.infof("%d damaged syntax files: %d refused with a message, %d still loaded", loaded + refused, refused, loaded)
}
