// A profiler for the parts that run the most. Off, it's nothing: `zone` compiles to no code.
//
//     odin build cli -out:bin/funC.exe -define:PROFILE=true
//     funC profile examples/showcase.func
//
// A zone is a named stretch of code. `zone(.Skip_Space)` at the top of a procedure times the rest
// of the procedure, and the table says how often each ran and how long it took in all, including the
// zones inside it. The time is the processor's cycle counter, which costs a few cycles per zone, so
// the numbers lean toward the small, often-called zones: read them as "where to look", and check
// a change against the rule attempts (Parse_Stats) and the wall time. Not thread safe: profile one
// parse at a time.
package lang

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"

PROFILE :: #config(PROFILE, false)

Zone :: enum {
	Parse_Rule, // a rule, with the memo of failures around it
	Rule_Body, // the rule itself: the difference is what the memo costs
	Parse_Kinds,
	Parse_List,
	Skip_Space,
	Peek_Byte,
	Match_Literal,
	Save_Restore,
	Add_Node,
	Print,
	Render,
	Check,
	Expand_Macros,
	Load_Syntax,
}

Zone_Total :: struct {
	calls:  int,
	cycles: u64,
}

zone_totals: [Zone]Zone_Total

// how many times each kind of rule was tried and how many succeeded: the kinds that are tried a lot and fail are the ones to make cheaper
rule_tries: [Node_Kind][2]int

rule_tried :: #force_inline proc(kind: Node_Kind, ok: bool) {
	when PROFILE {
		rule_tries[kind][0] += 1
		if ok do rule_tries[kind][1] += 1
	}
}

@(deferred_out = zone_stop)
zone :: #force_inline proc(which: Zone) -> (Zone, u64) {
	when PROFILE {
		return which, u64(intrinsics.read_cycle_counter())
	} else {
		return which, 0
	}
}

zone_stop :: #force_inline proc(which: Zone, started: u64) {
	when PROFILE {
		zone_totals[which].calls += 1
		zone_totals[which].cycles += u64(intrinsics.read_cycle_counter()) - started
	}
}

profile_reset :: proc() {
	zone_totals = {}
	rule_tries = {}
}

// the zones, the longest first. `seconds` is how long the whole measured run took, which turns cycles
// into time. Empty when the profiler isn't compiled in
profile_report :: proc(seconds: f64, allocator := context.temp_allocator) -> string {
	when !PROFILE {
		return ""
	}
	builder := strings.builder_make(allocator)
	order: [len(Zone)]Zone
	for which, index in Zone do order[index] = which
	slice.sort_by(order[:], proc(a, b: Zone) -> bool {return zone_totals[a].cycles > zone_totals[b].cycles})
	// the outermost zone has the whole run: its cycles are the scale
	total: u64
	for which in Zone do total = max(total, zone_totals[which].cycles)
	fmt.sbprintfln(&builder, "%-14s %10s %10s %8s %10s", "zone", "calls", "ms", "share", "ns/call")
	for which in order {
		entry := zone_totals[which]
		if entry.calls == 0 do continue
		milliseconds := seconds * 1000 * f64(entry.cycles) / f64(max(total, 1))
		fmt.sbprintfln(&builder, "%-14v %10d %10.3f %7.1f%% %10.0f", which, entry.calls, milliseconds, 100 * f64(entry.cycles) / f64(max(total, 1)), milliseconds * 1e6 / f64(entry.calls))
	}
	// the rules tried most, with how many of the tries matched
	kinds: [len(Node_Kind)]Node_Kind
	for kind, index in Node_Kind do kinds[index] = kind
	slice.sort_by(kinds[:], proc(a, b: Node_Kind) -> bool {return rule_tries[a][0] > rule_tries[b][0]})
	fmt.sbprintfln(&builder, "\n%-22s %10s %10s %7s", "rule", "tried", "matched", "hit")
	for kind in kinds[:12] {
		tries := rule_tries[kind]
		if tries[0] == 0 do continue
		fmt.sbprintfln(&builder, "%-22s %10d %10d %6.0f%%", KIND_NAMES[kind], tries[0], tries[1], 100 * f64(tries[1]) / f64(tries[0]))
	}
	return strings.to_string(builder)
}
