#+build !js
package c89

import "core:strings"
import "core:testing"

import "../../lang"

// A program with `#test` procedures, built as the tests' program under strict C89, and run: every test has to pass
run_tests_program :: proc(t: ^testing.T, source: string, name: string) -> (output: string, exit_code: int, ok: bool) {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	text := strings.clone(source, lang.tree_allocator(&tree))
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), text)
	lang.check(&tree, root, &diagnostics)
	c_source := generate(&tree, root, &diagnostics, context.temp_allocator, testing = true)
	if !testing.expect_value(t, len(diagnostics), 0) do return
	output, _, exit_code, ok = compile_and_run(t, c_source, name)
	return
}

@(test)
test_maps_run :: proc(t: ^testing.T) {
	output, exit_code, ok := run_tests_program(t, `package main

Color :: enum { Red, Green }

#test strings_and_numbers :: proc() {
    scores := make(map[string]int)
    scores["ann"] = 3
    scores["bob"] = 5
    scores["ann"] += 10
    expect_equal(scores["ann"], 13)
    expect_equal(scores["nobody"], 0)
    expect_equal(len(scores), 2)
    expect("bob" in scores)
    v, found := scores["bob"]
    expect(found)
    expect_equal(v, 5)
    delete_key(&scores, "bob")
    expect(!("bob" in scores))

    squares: map[int]int
    for i in 0..<1000 {
        squares[i] = i * i
    }
    expect_equal(len(squares), 1000)
    total := 0
    for key, value in squares {
        total += value - key * key
    }
    expect_equal(total, 0)
    for i in 0..<1000 {
        if i % 2 == 0 {
            delete_key(&squares, i)
        }
    }
    expect_equal(len(squares), 500)
    clear(&squares)
    expect_equal(len(squares), 0)

    names: map[Color]string
    names[Color.Green] = "green"
    expect(names[Color.Green] == "green")
    delete(scores)
    delete(squares)
}

main :: proc() {
}
`, "maps")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	testing.expect(t, strings.contains(output, "1 of 1 tests passed"), output)
}

@(test)
test_results_literals_and_or_return_run :: proc(t: ^testing.T) {
	output, exit_code, ok := run_tests_program(t, `package main

divide :: proc(a: int, b: int) -> (int, bool) {
    if b == 0 {
        return 0, false
    }
    return a / b, true
}

half_twice :: proc(n: int) -> (int, bool) {
    a := divide(n, 2) or_return
    b := divide(a, 1) or_return
    return a + b, true
}

apply :: proc(f: proc(int) -> int, v: int) -> int {
    return f(v)
}

#test results :: proc() {
    q, found := divide(7, 2)
    expect(found)
    expect_equal(q, 3)
    _, bad := divide(1, 0)
    expect(!bad)
    both, fine := half_twice(8)
    expect(fine)
    expect_equal(both, 8)
    q, found = divide(9, 3)
    expect_equal(q, 3)
}

#test literals :: proc() {
    double := proc(n: int) -> int {
        return n * 2
    }
    expect_equal(apply(double, 4), 8)
    expect_equal(apply(proc(n: int) -> int {
        return n + 1
    }, 4), 5)
}

main :: proc() {
}
`, "results")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	testing.expect(t, strings.contains(output, "2 of 2 tests passed"), output)
}

@(test)
test_variadics_and_characters_run :: proc(t: ^testing.T) {
	output, exit_code, ok := run_tests_program(t, `package main

sum :: proc(label: int, numbers: ..int) -> int {
    total := 0
    for number in numbers {
        total += number
    }
    return total + label * 0
}

#test variadics :: proc() {
    expect_equal(sum(0), 0)
    expect_equal(sum(0, 1, 2, 3), 6)
    expect_equal(sum(9, 10), 10)
}

pick :: proc(n: int) -> int {
    if n < 0 {
        return 1
    } else if n == 0 {
        return 2
    } else {
        return 3
    }
}

#test else_if :: proc() {
    expect_equal(pick(-5), 1)
    expect_equal(pick(0), 2)
    expect_equal(pick(7), 3)
}

calls := 0

next_bytes :: proc() -> []u8 {
    calls += 1
    return make([]u8, 2)
}

#test conversions_evaluate_once :: proc() {
    text := string(next_bytes())
    expect_equal(len(text), 2)
    expect_equal(calls, 1)
}

#test characters :: proc() {
    letter: rune = 'a'
    expect_equal(letter, 97)
    expect_equal('z' - 'a', 25)
    expect_equal('\n', 10)
}
`, "variadics")
	if !ok do return
	testing.expect_value(t, exit_code, 0)
	testing.expect(t, strings.contains(output, "4 of 4 tests passed"), output)
}
