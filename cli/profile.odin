// funC profile: where the time goes, from reading a program to the C it comes to.
package main

import "core:fmt"
import "core:os"
import "core:time"

import "../backends/c89"
import "../lang"
import "../meta"

PROFILE_RUNS :: 200

// Each phase is timed over many runs, because one run of a few milliseconds says little. The program
// must be correct: a mistake in it would be measuring the error path.
profile_command :: proc(path: string) -> bool {
	open_project(path)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		fmt.eprintf("funC: cannot read %s: %v\n", path, err)
		return false
	}
	source := string(data)
	syntax := lang.find_syntax_for_path(path)
	if syntax == nil do syntax = lang.find_syntax("func")

	phases := [?]string{"parse", "expand", "check", "c89", "print (odin)", "render (odin)", "print (all views)"}
	spent: [len(phases)]time.Duration
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	odin := lang.find_syntax("odin")
	nodes, attempts: int
	lang.profile_reset()
	whole := time.now()
	for _ in 0 ..< PROFILE_RUNS {
		lang.tree_reset(&tree)
		started := time.now()
		root, diagnostics := lang.parse(&tree, syntax, source)
		spent[0] += time.since(started)
		if len(diagnostics) > 0 {
			print_diagnostics(path, source, diagnostics[:], syntax)
			return false
		}
		nodes, attempts = len(tree.nodes), tree.stats.rule_attempts

		started = time.now()
		program := meta.expand(&tree, root, &project, &diagnostics)
		spent[1] += time.since(started)

		started = time.now()
		lang.check(&tree, program, &diagnostics)
		spent[2] += time.since(started)
		if len(diagnostics) > 0 {
			print_diagnostics(path, source, diagnostics[:], syntax)
			return false
		}

		started = time.now()
		c89.generate(&tree, program, &diagnostics, context.temp_allocator)
		spent[3] += time.since(started)

		started = time.now()
		lang.print_tree(&tree, odin, program, context.temp_allocator)
		spent[4] += time.since(started)

		started = time.now()
		lang.render_tree(&tree, odin, program, context.temp_allocator)
		spent[5] += time.since(started)

		// every view, the ones with other spellings (pipe, method) and the ones that fall back to the tree form too
		started = time.now()
		for view in lang.syntaxes do lang.print_tree(&tree, view, program, context.temp_allocator)
		spent[6] += time.since(started)
		free_all(context.temp_allocator)
	}
	seconds := time.duration_seconds(time.since(whole))

	total: time.Duration
	for each in spent do total += each
	fmt.printfln("%s: %d bytes, %d nodes, %d rule attempts to parse (%d per 100 nodes)", path, len(source), nodes, attempts, attempts * 100 / max(nodes, 1))
	fmt.printfln("%-14s %12s %7s", "phase", "per run", "share")
	for name, index in phases {
		fmt.printfln("%-14s %12v %6.1f%%", name, spent[index] / PROFILE_RUNS, 100 * f64(spent[index]) / f64(max(total, 1)))
	}
	fmt.printfln("memory: %d KB for the tree, %d KB reserved", tree.arena.total_used / 1024, tree.arena.total_reserved / 1024)
	fmt.printfln("parsing speed: %.1f MB/s", f64(len(source)) * PROFILE_RUNS / time.duration_seconds(spent[0]) / 1e6)
	if report := lang.profile_report(seconds); report != "" {
		fmt.println()
		fmt.print(report)
	} else {
		fmt.println("\n(inside the parser: build with -define:PROFILE=true)")
	}
	return true
}
