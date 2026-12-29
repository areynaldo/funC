#+build !js
package c89

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "../../lang"

SHOWCASE_FILE :: #load("../../examples/showcase.func", string)

// what examples/showcase.func prints
SHOWCASE_OUTPUT :: `total: 14 length: 4
window: 2 1 4
13 4
8 9
1
green or blue 5
wet
false
12 6
9 2.5
2 1
42
pair 2.5 1
4
8.75
3 4
7
5 3
10 16 100 50
100 9
3 64 8 4 9
5 0
12 3 true false
25 6 0
0
loop 0
loop 1
loop 3
4
deferred
`

generate_showcase :: proc(t: ^testing.T, syntax_name: string) -> string {
	text, _ := strings.replace_all(SHOWCASE_FILE, "\r\n", "\n", context.temp_allocator)
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("func"), text)
	if syntax_name != "func" {
		// through that syntax's view of the program, and back
		view := lang.print_tree(&tree, lang.find_syntax(syntax_name), root, context.temp_allocator)
		root, diagnostics = lang.parse(&tree, lang.find_syntax(syntax_name), view)
	}
	lang.check(&tree, root, &diagnostics)
	output := generate(&tree, root, &diagnostics, context.temp_allocator)
	testing.expect_value(t, len(diagnostics), 0)
	return output
}

// the generated C is the same whichever syntax the program was written in
@(test)
test_showcase_same_c_from_every_syntax :: proc(t: ^testing.T) {
	want := generate_showcase(t, "func")
	for candidate in lang.syntaxes {
		testing.expectf(t, generate_showcase(t, candidate.name) == want, "%s gives different C", candidate.name)
	}
}

C_COMPILERS :: [?][]string{{"zig", "cc"}, {"cc"}, {"gcc"}, {"clang"}}

// Builds C source as strict C89 with the first compiler that's there and runs it.
// ok = false when there is no compiler, which is no reason to fail the tests
compile_and_run :: proc(t: ^testing.T, source: string, name: string) -> (output, errors: string, exit_code: int, ok: bool) {
	directory, directory_error := os.temp_directory(context.temp_allocator)
	if directory_error != nil do return
	base := fmt.tprintf("%s/funC_test_%s", directory, name)
	source_path, program_path := fmt.tprintf("%s.c", base), fmt.tprintf("%s.exe", base)
	if os.write_entire_file(source_path, source) != nil do return
	defer os.remove(source_path)
	defer os.remove(program_path)
	for compiler in C_COMPILERS {
		command := make([dynamic]string, context.temp_allocator)
		append(&command, ..compiler)
		append(&command, "-std=c89", "-pedantic", "-Wall", "-Wextra", "-Werror", source_path, "-o", program_path)
		state, _, compiler_errors, launch_error := os.process_exec({command = command[:]}, context.temp_allocator)
		if launch_error != nil do continue // not installed
		if !testing.expectf(t, state.exit_code == 0, "the C compiler rejected the output:\n%s", string(compiler_errors)) do return
		run_state, run_output, run_errors, run_error := os.process_exec({command = {program_path}}, context.temp_allocator)
		if run_error != nil do return
		return string(run_output), string(run_errors), run_state.exit_code, true
	}
	return
}

@(test)
test_showcase_builds_and_runs :: proc(t: ^testing.T) {
	output, _, exit_code, ok := compile_and_run(t, generate_showcase(t, "func"), "showcase")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, SHOWCASE_OUTPUT)
}

// an index out of range stops the program, unless it's in a `#no_bounds_check` block
@(test)
test_bounds_check :: proc(t: ^testing.T) {
	check_program :: proc(t: ^testing.T, body: string, name: string) -> (errors: string, exit_code: int, ok: bool) {
		tree: lang.Tree
		lang.tree_init(&tree)
		defer lang.tree_destroy(&tree)
		source := strings.concatenate({"package main\nimport \"core:fmt\"\nmain :: proc() {\n    numbers: [3]int\n    values := make([]int, 2)\n    i := 3\n", body, "\n}"}, context.temp_allocator)
		root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), source)
		lang.check(&tree, root, &diagnostics)
		c_source := generate(&tree, root, &diagnostics, context.temp_allocator)
		if !testing.expect_value(t, len(diagnostics), 0) do return
		_, errors, exit_code, ok = compile_and_run(t, c_source, name)
		return
	}
	if errors, exit_code, ok := check_program(t, "    numbers[i] = 1", "array"); ok {
		testing.expect_value(t, exit_code, 1)
		testing.expect(t, strings.contains(errors, "index 3 is out of range 0..<3"), errors)
	}
	if errors, exit_code, ok := check_program(t, "    values[i] = 1", "slice"); ok {
		testing.expect_value(t, exit_code, 1)
		testing.expect(t, strings.contains(errors, "index 3 is out of range 0..<2"), errors)
	}
	if errors, exit_code, ok := check_program(t, "    fmt.println(len(values[:i]))", "cut"); ok {
		testing.expect_value(t, exit_code, 1)
		testing.expect(t, strings.contains(errors, "slice 0:3 is out of range"), errors)
	}
}

// the parts of the language the showcase leaves out: nested arrays, arrays and procedures in structs and unions,
// a union switch with `nil`, `defer` and `switch` inside loops, narrow integers that wrap
STRESS :: `package main
import "core:fmt"

Vector :: struct {x: f32, y: f32}
Body :: struct {position: Vector, history: [3]Vector, next: ^Body}
Grid :: [2][3]int
Event :: union {int, Vector, [2]int}
Handler :: proc(^Body) -> bool

make_grid :: proc() -> [2][3]int {
    grid: [2][3]int
    for row in 0..<2 {
        for column in 0..<3 {
            grid[row][column] = row * 10 + column
        }
    }
    return grid
}

first_even :: proc(items: []int) -> int {
    for item in items {
        if item % 2 == 0 {
            return item
        }
    }
    return -1
}

describe :: proc(event: Event) -> string {
    switch value in event {
    case int:
        if value > 10 {
            return "big int"
        }
        return "int"
    case Vector:
        return "vector"
    case [2]int:
        return "pair"
    case nil:
        return "nothing"
    }
    return "?"
}

count_down :: proc(start: int) -> int {
    defer fmt.println("counted")
    total := 0
    for i in 0..<start {
        switch i % 3 {
        case 0:
            continue
        case 1:
            total += i
        case:
            if i > 6 {
                return total
            }
        }
    }
    return total
}

smallest :: proc(items: []$T) -> T {
    best := items[0]
    for item in items {
        if item < best {
            best = item
        }
    }
    return best
}

always :: proc(body: ^Body) -> bool {
    return body.position.x > 0.0
}

main :: proc() {
    grid := make_grid()
    fmt.println(grid[1][2], len(grid), len(grid[0]))
    for row in make_grid() {
        fmt.println(row[0], row[2])
    }

    data: [5]int
    data[0] = 3
    data[1] = 8
    data[2] = 5
    data[3] = 6
    data[4] = 1
    fmt.println(first_even(data[:]), first_even(data[2:3]), smallest(data[:]))

    body := Body{Vector{1.0, 2.0}}
    body.history[1].y = 4.5
    other := Body{}
    other.next = &body
    handler: Handler = always
    fmt.println(body.history[1].y, other.next.position.y, handler(&body), handler(&other))
    fmt.println(other.next == &body, other.next == nil)

    fmt.println(describe(1), describe(50), describe(Vector{}), describe([2]int{1, 2}), describe(nil))
    fmt.println(count_down(10))

    word := "stress"
    if word == "stress" && word != "other" {
        fmt.println("equal", len(word))
    }
    letters: u8 = 250
    letters += 10
    fmt.println(letters)
    small: i8 = 127
    small = small + 1
    fmt.println(small)
    mask: u32 = 1 << 31
    fmt.println(mask >> 30)
    ok := !(3 > 2) || 1.5 < 2.5
    fmt.println(ok)
}`

STRESS_OUTPUT :: `12 2 3
0 2
10 12
8 -1 1
4.5 2 true false
true false
int big int vector pair nothing
counted
12
equal 6
4
-128
2
true
`

@(test)
test_stress_builds_and_runs :: proc(t: ^testing.T) {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), STRESS)
	lang.check(&tree, root, &diagnostics)
	c_source := generate(&tree, root, &diagnostics, context.temp_allocator)
	if !testing.expect_value(t, len(diagnostics), 0) do return
	output, _, exit_code, ok := compile_and_run(t, c_source, "stress")
	if !ok do return
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, STRESS_OUTPUT)
}

// dynamic arrays, slice literals and nil slices, allocators: the heap and an arena
MEMORY :: `package main
import "core:fmt"

Item :: struct {id: int, weight: f32}
Value :: union {int, f64}
Bag :: struct {items: [dynamic]Item, label: string}

total :: proc(numbers: []int) -> int {
    sum := 0
    for number in numbers {
        sum += number
    }
    return sum
}

collect :: proc(limit: int, allocator: Allocator) -> [dynamic]int {
    result := make([dynamic]int, allocator)
    for i in 0..<limit {
        append(&result, i * i)
    }
    return result
}

smallest :: proc(items: [dynamic]$T) -> T {
    best := items[0]
    for item in items {
        if item < best {
            best = item
        }
    }
    return best
}

main :: proc() {
    numbers: [dynamic]int
    fmt.println(len(numbers), cap(numbers), numbers[:] == nil)
    for i in 1..=10 {
        append(&numbers, i)
    }
    fmt.println(len(numbers), cap(numbers), numbers[9], total(numbers[2:5]))
    fmt.println(pop(&numbers), len(numbers))
    clear(&numbers)
    fmt.println(len(numbers))
    delete(numbers)

    literal := [dynamic]int{4, 8, 2}
    append(&literal, 1)
    fmt.println(smallest(literal), len(literal))
    delete(literal)

    fixed := []int{3, 4, 5}
    fmt.println(total(fixed), len(fixed), total([]int{1, 2}))
    empty: []int = nil
    fmt.println(empty == nil, fixed == nil, len(empty))
    for i in 0..<2 {
        pair := []f32{1.5, f32(i)}
        fmt.println(pair[1])
    }

    arena := arena_allocator(1024)
    squares := collect(6, arena)
    fmt.println(squares[5], len(squares))
    names := make([]int, 4, arena)
    names[3] = 7
    box := new(Item, arena)
    box.id = 9
    fmt.println(names[3], box.id)
    arena_reset(arena)
    again := new(Item, arena)
    fmt.println(again.id)
    arena_destroy(arena)

    heap := heap_allocator()
    more := make([dynamic]Item, 2, heap)
    append(&more, Item{1, 2.5})
    more[0].weight = 3
    fmt.println(len(more), cap(more), more[0].weight, more[0].id)
    delete(more)

    values := make([dynamic]Value)
    append(&values, 4)
    append(&values, 2.5)
    fmt.println(len(values))
    delete(values)

    bag: Bag
    append(&bag.items, Item{5, 1.0})
    fmt.println(len(bag.items), bag.items[0].id)
    delete(bag.items)

    scratch := make([]int, 2)
    free(new(int), heap)
    delete(scratch, heap)
}`

MEMORY_OUTPUT :: `0 0 true
10 16 10 12
10 9
0
1 4
12 3 3
true false 0
0
1
25 6
7 9
0
1 2 3 1
2
1 5
`

@(test)
test_memory_builds_and_runs :: proc(t: ^testing.T) {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), MEMORY)
	lang.check(&tree, root, &diagnostics)
	c_source := generate(&tree, root, &diagnostics, context.temp_allocator)
	if !testing.expect_value(t, len(diagnostics), 0) do return
	output, _, exit_code, ok := compile_and_run(t, c_source, "memory")
	if !ok do return
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, MEMORY_OUTPUT)
}

TYPES_FILE :: #load("../../examples/types.func", string)

// what examples/types.func prints: every size of integer and float, and strings as Odin has them
TYPES_OUTPUT :: `integers: 100 30000 2000000000 9000000000
unsigned: 250 65000 4000000000 18000000000
sum: 11000000000 36000000000
floats: 1.5 3.14159 4.71239
narrowing: -56 4
Hellope has 7 bytes
first byte: 72 last byte: 101
slice: Hello pe
l count: 2
checksum: 2470367783
starts with Hell: true starts with Help: false
compare: true false true false
empty: 0 true
`

@(test)
test_types_build_and_run :: proc(t: ^testing.T) {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("func"), TYPES_FILE)
	lang.check(&tree, root, &diagnostics)
	c_source := generate(&tree, root, &diagnostics, context.temp_allocator)
	if !testing.expect_value(t, len(diagnostics), 0) do return
	output, _, exit_code, ok := compile_and_run(t, c_source, "types")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, TYPES_OUTPUT)
}

ZOO_FILE :: #load("../../examples/zoo.func", string)

// what examples/zoo.func prints: structs, a union, an enum, strings, and columns made by hand
ZOO_OUTPUT :: `== Welcome to the funC zoo ==

the zoo is full, 5 of 5 places taken

name      kind  age  weight
------------------------------
Whiskers  cat   7    4.5 kg
Rex       dog   3    12 kg
Tweety    bird  1    0.25 kg
Biscuit   dog   10   20.5 kg
Luna      cat   2    3.75 kg
------------------------------

fed everyone, 1250 grams of food in total
heaviest: Biscuit at 20.75 kg

the pets' corner:
  - a cat with 9 lives
  - a dog that knows 4 tricks
  - a bird with a wingspan of 1.2 m
`

@(test)
test_zoo_builds_and_runs :: proc(t: ^testing.T) {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	root, diagnostics := lang.parse(&tree, lang.find_syntax("func"), ZOO_FILE)
	lang.check(&tree, root, &diagnostics)
	c_source := generate(&tree, root, &diagnostics, context.temp_allocator)
	if !testing.expect_value(t, len(diagnostics), 0) do return
	output, _, exit_code, ok := compile_and_run(t, c_source, "zoo")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, ZOO_OUTPUT)
}

// `n := n * 2` is the new n made from the old one: in C the new name is in scope from its own declarator on
@(test)
test_variable_made_from_the_one_it_hides :: proc(t: ^testing.T) {
	tree: lang.Tree
	lang.tree_init(&tree)
	defer lang.tree_destroy(&tree)
	source := "package main\nimport \"core:fmt\"\ntwice :: proc(n: int) -> int {\n    n := n * 2\n    return n\n}\nmain :: proc() {\n    fmt.println(twice(4))\n}"
	root, diagnostics := lang.parse(&tree, lang.find_syntax("odin"), source)
	lang.check(&tree, root, &diagnostics)
	c_source := generate(&tree, root, &diagnostics, context.temp_allocator)
	if !testing.expect_value(t, len(diagnostics), 0) do return
	if output, _, exit_code, ok := compile_and_run(t, c_source, "shadow"); ok {
		testing.expect_value(t, exit_code, 0)
		testing.expect_value(t, strings.trim_space(output), "8")
	}
}

GENERIC_TYPES_PROGRAM :: `package main
import "core:fmt"

Pair :: struct(A: typeid, B: typeid) {
    first: A,
    second: B,
}

Node :: struct(T: typeid) {
    value: T,
    next: ^Node(T),
}

Buffer :: struct(N: int) {
    data: [N]u8,
}

Shape :: union(T: typeid) {T, bool}

swap :: proc(p: Pair($A, $B)) -> Pair(B, A) {
    return Pair(B, A){p.second, p.first}
}

first_of :: proc(buffer: Buffer($N)) -> u8 {
    return buffer.data[0]
}

sum :: proc(list: ^Node(i32)) -> i32 {
    total: i32 = 0
    current := list
    for current != nil {
        total += current.value
        current = current.next
    }
    return total
}

main :: proc() {
    p := Pair(i32, f32){1, 2.5}
    q := swap(p)
    fmt.println(q.first, q.second)

    last := Node(i32){3, nil}
    head := Node(i32){4, &last}
    fmt.println(sum(&head))

    b: Buffer(4)
    b.data[0] = 7
    fmt.println(first_of(b), len(b.data))

    s: Shape(i32) = 9
    switch v in s {
    case i32:
        fmt.println("i32", v)
    case bool:
        fmt.println("bool")
    }
}
`

@(test)
test_generic_types_build_and_run :: proc(t: ^testing.T) {
	c := generate_from_odin(t, GENERIC_TYPES_PROGRAM)
	output, _, exit_code, ok := compile_and_run(t, c, "generic_types")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, "2.5 1\n7\n7 4\ni32 9\n")
}

// `context.allocator` is what `new`, `make`, `append` and the rest use when they're given none; a block that sets it
// puts it back when it ends, and what it calls sees the change meanwhile
CONTEXT_PROGRAM :: `package main
import "core:fmt"

grab :: proc() -> int {
    numbers := make([]int, 100)
    return len(numbers)
}

main :: proc() {
    small := arena_allocator(64)
    fmt.println(grab())
    if true {
        context.allocator = arena_allocator(65536)
        fmt.println(grab())
        items: [dynamic]int
        append(&items, 1, 2, 3)
        fmt.println(len(items))
    }
    fmt.println(grab())
    BODY
}
`

@(test)
test_context_allocator_scopes_to_its_block :: proc(t: ^testing.T) {
	// the block's change is gone after it: the heap again, which has room for what the arena of 64 bytes hasn't
	program, _ := strings.replace(CONTEXT_PROGRAM, "BODY", "context.allocator = small\n    context.allocator = heap_allocator()\n    fmt.println(grab())", 1, context.temp_allocator)
	output, _, exit_code, ok := compile_and_run(t, generate_from_odin(t, program), "context_scope")
	if !ok {
		testing.expect(t, true, "no C compiler found: skipped")
		return
	}
	testing.expect_value(t, exit_code, 0)
	got, _ := strings.replace_all(output, "\r\n", "\n", context.temp_allocator)
	testing.expect_value(t, got, "100\n100\n3\n100\n100\n")

	// the small arena really is in force while it is the context: grab() asks it for 800 bytes and the program ends
	failing, _ := strings.replace(CONTEXT_PROGRAM, "BODY", "context.allocator = small\n    fmt.println(grab())", 1, context.temp_allocator)
	_, errors, failing_exit_code, failing_ok := compile_and_run(t, generate_from_odin(t, failing), "context_small")
	if failing_ok {
		testing.expect_value(t, failing_exit_code, 1)
		testing.expect(t, strings.contains(errors, "the arena is full"), errors)
	}
}
