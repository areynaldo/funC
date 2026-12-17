#+build !js
// Parse speed on the larger examples, in every syntax. Off by default (it takes a while unoptimized):
//   odin test lang -o:speed -define:BENCH=true -define:ODIN_TEST_NAMES=lang.bench_parse
package lang

import "core:fmt"
import "core:log"
import "core:os"
import "core:testing"
import "core:time"

@(test)
bench_parse :: proc(t: ^testing.T) {
	when !#config(BENCH, false) do return
	for file in ([]string{"examples/showcase.func", "examples/zoo.func"}) {
		data, err := os.read_entire_file(fmt.tprintf("%s", file), context.allocator)
		if err != nil do continue
		defer delete(data)
		for name in ([]string{"func", "odin", "python", "haskell"}) {
			tree: Tree
			tree_init(&tree)
			defer tree_destroy(&tree)
			root, _ := parse(&tree, syntax("func"), string(data))
			text := print_tree(&tree, syntax(name), root, context.temp_allocator)
			N :: 200
			start := time.now()
			for _ in 0 ..< N {
				tree_reset(&tree)
				parse(&tree, syntax(name), text)
			}
			each := time.since(start) / N
			log.infof("%s as %s: %d bytes, %v per parse", file, name, len(text), each)
		}
	}
}
