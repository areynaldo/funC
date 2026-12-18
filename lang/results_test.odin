#+build !js
package lang

import "core:strings"
import "core:testing"

@(test)
test_several_results_check :: proc(t: ^testing.T) {
	good := messages_of(`package main
divide :: proc(a: int, b: int) -> (int, bool) {
    if b == 0 {
        return 0, false
    }
    return a / b, true
}

forward :: proc(a: int) -> (int, bool) {
    return divide(a, 2)
}

main :: proc() {
    q, ok := divide(7, 2)
    _, again := divide(1, 0)
    q, ok = divide(9, 3)
    divide(1, 1)
}`)
	testing.expect_value(t, len(good), 0)
}

@(test)
test_several_results_are_checked :: proc(t: ^testing.T) {
	few := messages_of(`package main
two :: proc() -> (int, bool) {
    return 1
}`)
	testing.expect(t, len(few) == 1 && strings.contains(few[0], "mismatched") || len(few) == 1 && strings.contains(few[0], "returns"), strings.join(few, "; ", context.temp_allocator))

	wrong_type := messages_of(`package main
two :: proc() -> (int, bool) {
    return 1, 2
}`)
	testing.expect_value(t, len(wrong_type), 1)

	count := messages_of(`package main
two :: proc() -> (int, bool) {
    return 1, true
}

main :: proc() {
    a, b, c := two()
}`)
	testing.expect(t, len(count) >= 1 && strings.contains(count[0], "2 values"), strings.join(count, "; ", context.temp_allocator))

	single := messages_of(`package main
two :: proc() -> (int, bool) {
    return 1, true
}

main :: proc() {
    x := two()
}`)
	testing.expect(t, len(single) == 1 && strings.contains(single[0], "gives 2 values"), strings.join(single, "; ", context.temp_allocator))

	extra := messages_of(`package main
one :: proc() -> int {
    return 1, 2
}`)
	testing.expect_value(t, len(extra), 1)
}

@(test)
test_or_return_checks :: proc(t: ^testing.T) {
	good := messages_of(`package main
root :: proc(n: int) -> (int, bool) {
    return n, true
}

twice :: proc(n: int) -> (int, bool) {
    a := root(n) or_return
    root(a) or_return
    return a, true
}`)
	testing.expect_value(t, len(good), 0)

	no_result := messages_of(`package main
root :: proc(n: int) -> (int, bool) {
    return n, true
}

main :: proc() {
    a := root(1) or_return
}`)
	testing.expect(t, len(no_result) >= 1 && strings.contains(no_result[0], "no result"), strings.join(no_result, "; ", context.temp_allocator))

	wrong_end := messages_of(`package main
root :: proc(n: int) -> (int, bool) {
    return n, true
}

other :: proc() -> (int, int) {
    a := root(1) or_return
    return a, a
}`)
	testing.expect(t, len(wrong_end) >= 1 && strings.contains(wrong_end[0], "ends in"), strings.join(wrong_end, "; ", context.temp_allocator))

	inside := messages_of(`package main
root :: proc(n: int) -> (int, bool) {
    return n, true
}

other :: proc() -> (int, bool) {
    a := root(1) or_return + 1
    return a, true
}`)
	testing.expect(t, len(inside) >= 1 && strings.contains(inside[0], "whole right side"), strings.join(inside, "; ", context.temp_allocator))
}

@(test)
test_procedure_literals_see_only_the_file :: proc(t: ^testing.T) {
	good := messages_of(`package main
apply :: proc(f: proc(int) -> int, v: int) -> int {
    return f(v)
}

main :: proc() {
    double := proc(n: int) -> int {
        return n * 2
    }
    apply(double, 2)
    apply(proc(n: int) -> int {
        return n + 1
    }, 2)
}`)
	testing.expect_value(t, len(good), 0)

	captured := messages_of(`package main
main :: proc() {
    base := 10
    add := proc(n: int) -> int {
        return n + base
    }
}`)
	testing.expect(t, len(captured) == 1 && strings.contains(captured[0], "`base` is not defined"), strings.join(captured, "; ", context.temp_allocator))

	missing_return := messages_of(`package main
main :: proc() {
    f := proc(n: int) -> int {
        n = n + 1
    }
}`)
	testing.expect_value(t, len(missing_return), 1)
}

@(test)
test_maps_check :: proc(t: ^testing.T) {
	good := messages_of(`package main
main :: proc() {
    scores := make(map[string]int)
    scores["ann"] = 1
    scores["ann"] += 2
    v, ok := scores["ann"]
    if "ann" in scores {
        delete_key(&scores, "ann")
    }
    for key, value in scores {
        n := len(key) + value
    }
    items := []int{1, 2}
    for value, index in items {
        n := value + index
    }
    clear(&scores)
    delete(scores)
}`)
	testing.expect_value(t, len(good), 0)

	bad_key := messages_of(`package main
main :: proc() {
    m: map[f64]int
}`)
	testing.expect(t, len(bad_key) == 1 && strings.contains(bad_key[0], "keyed by"), strings.join(bad_key, "; ", context.temp_allocator))

	wrong_key := messages_of(`package main
main :: proc() {
    m := make(map[string]int)
    m[1] = 2
}`)
	testing.expect(t, len(wrong_key) >= 1 && strings.contains(wrong_key[0], "keyed by"), strings.join(wrong_key, "; ", context.temp_allocator))

	field := messages_of(`package main
P :: struct {x: int}
main :: proc() {
    m := make(map[int]P)
    m[1].x = 2
}`)
	testing.expect_value(t, len(field), 1)
}

@(test)
test_variadic_checks :: proc(t: ^testing.T) {
	good := messages_of(`package main

sum :: proc(first: int, rest: ..int) -> int {
    return first
}

main :: proc() {
    a := sum(1)
    b := sum(1, 2, 3)
}
`)
	testing.expect_value(t, len(good), 0)
	bad := messages_of(`package main

sum :: proc(first: int, rest: ..int) -> int {
    return first
}

main :: proc() {
    a := sum()
    b := sum(1, "x")
    c: ..int
}
`)
	testing.expect(t, len(bad) >= 3, strings.join(bad, "; ", context.temp_allocator))
}

@(test)
test_core_packages_in_funC :: proc(t: ^testing.T) {
	project := Project{}
	good := messages_of(`package main
import "core:strings"
import "core:os"
main :: proc() {
    ok := strings.contains("abc", "b")
    data, found := os.read_entire_file("x")
    pieces := strings.split("a,b", ",")
}`, &project)
	testing.expect_value(t, len(good), 0)
	if len(good) > 0 do testing.expect(t, false, good[0])
}

@(test)
test_else_if_in_every_view :: proc(t: ^testing.T) {
	source := `package main
pick :: proc(n: int) -> int {
    if n < 0 {
        return 1
    } else if n == 0 {
        return 2
    } else {
        return 3
    }
}`
	tree: Tree
	tree_init(&tree)
	defer tree_destroy(&tree)
	root, diagnostics := parse(&tree, syntax("odin"), strings.clone(source, tree_allocator(&tree)))
	testing.expect_value(t, len(diagnostics), 0)
	canonical := print_tree(&tree, syntax("func"), root, context.temp_allocator)
	for name in ([]string{"odin", "rust", "go", "lua", "python", "gdscript", "c", "haskell", "lisp"}) {
		view := syntax(name)
		written := print_tree(&tree, view, root, context.temp_allocator)
		again: Tree
		tree_init(&again)
		defer tree_destroy(&again)
		again_root, again_diagnostics := parse(&again, view, strings.clone(written, tree_allocator(&again)))
		testing.expect_value(t, len(again_diagnostics), 0)
		testing.expect(t, print_tree(&again, syntax("func"), again_root, context.temp_allocator) == canonical, name)
	}
}
