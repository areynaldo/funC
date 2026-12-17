// How long it takes to get a program all the way to C. Off by default:
//   odin test meta -o:speed -define:BENCH=true -define:ODIN_TEST_NAMES=meta.bench_pipeline
package meta

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import "../backends/c89"
import "../lang"

@(test)
bench_pipeline :: proc(t: ^testing.T) {
	when !#config(BENCH, false) do return
	data, err := os.read_entire_file("examples/flappy/flappy.fodin", context.allocator)
	if err != nil do return
	defer delete(data)
	project := lang.Project{}
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	source := strings.clone(string(data), context.allocator)
	defer delete(source)
	phases := [4]time.Duration{}
	N :: 200
	for _ in 0 ..< N {
		lang.tree_reset(&tree)
		start := time.now()
		root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), source)
		phases[0] += time.since(start)
		start = time.now()
		program := expand(&tree, root, &project, &diagnostics)
		phases[1] += time.since(start)
		start = time.now()
		lang.check(&tree, program, &diagnostics)
		phases[2] += time.since(start)
		start = time.now()
		c89.generate(&tree, program, &diagnostics, context.temp_allocator)
		phases[3] += time.since(start)
		free_all(context.temp_allocator)
		delete(diagnostics)
	}
	log.infof("flappy, per run: parse %v, expand (packages) %v, check %v, c89 %v", phases[0] / N, phases[1] / N, phases[2] / N, phases[3] / N)
}
