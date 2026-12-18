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
