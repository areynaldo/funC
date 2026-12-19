#+build !js
package lang

import "core:os"
import "core:strings"
import "core:testing"

Reported :: struct {
	message: string,
	start:   u32,
}

reported: [dynamic]Reported

remember_report :: proc(path: string, text: string, diagnostics: []Diagnostic) {
	for diagnostic in diagnostics {
		append(&reported, Reported{strings.clone(diagnostic_message(diagnostic, context.temp_allocator), context.temp_allocator), diagnostic.start})
	}
}

// a syntax file with a mistake is reported with what is wrong and where, not as a blank diagnostic at the first byte
@(test)
syntax_directory_errors_name_the_rule :: proc(t: ^testing.T) {
	temporary, _ := os.temp_directory(context.temp_allocator)
	directory := strings.concatenate({temporary, "/funC_test_syntax_directory"}, context.temp_allocator)
	_ = os.make_directory(directory)
	defer os.remove_all(directory)
	path := strings.concatenate({directory, "/bad.syntax"}, context.temp_allocator)
	text := "name = bad\nextension = .fbad\nproc = name '(' ')' body\n"
	testing.expect(t, os.write_entire_file(path, text) == nil)

	reported = make([dynamic]Reported, context.temp_allocator)
	load_syntax_directory(directory, remember_report)
	testing.expect(t, len(reported) > 0)
	for report in reported {
		testing.expectf(t, strings.contains(report.message, "the `proc` rule doesn't use"), "message: %q", report.message)
		testing.expectf(t, int(report.start) == strings.index(text, "proc"), "the error starts at byte %d, the rule at %d", report.start, strings.index(text, "proc"))
	}
}
