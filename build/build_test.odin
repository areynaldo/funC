package build

import "core:strings"
import "core:testing"

import "../lang"

@(test)
command_line_for_a_program_that_calls_c :: proc(t: ^testing.T) {
	project, _ := lang.parse_project("include = inc\nlibs = lib\nsources = shim.c\nflags = -lgdi32 -O2\n", "/work", context.temp_allocator)
	compiler := []string{"zig", "cc"}
	command := command_line(&project, compiler, "game.c", "game.exe", {"raylib"}, true)
	line := strings.join(command, " ", context.temp_allocator)
	testing.expect(t, strings.has_prefix(line, "zig cc -std=gnu99"), line)
	// relative paths are from the folder of the project file, with whichever separator the system uses
	testing.expect(t, strings.contains(line, "-I/work/inc") || strings.contains(line, "-I\\work\\inc"), line)
	testing.expect(t, strings.contains(line, "shim.c"), line)
	// a library nobody provided is left to the system: `-lraylib`
	testing.expect(t, strings.contains(line, "-lraylib"), line)
	testing.expect(t, strings.contains(line, "-lgdi32 -O2"), line)
	testing.expect(t, strings.has_suffix(line, "-o game.exe"), line)
}

@(test)
programs_without_c_libraries_stay_strict_c89 :: proc(t: ^testing.T) {
	project := lang.Project{}
	command := command_line(&project, {"gcc"}, "a.c", "a", nil, false)
	line := strings.join(command, " ", context.temp_allocator)
	testing.expect(t, strings.contains(line, "-std=c89 -pedantic"), line)
	testing.expect(t, !strings.contains(line, "gnu99"), line)
}

@(test)
libraries_are_found_in_the_project_folders :: proc(t: ^testing.T) {
	// a name no folder has goes to the system
	project := lang.Project{lib_dirs = {"/nowhere"}}
	testing.expect_value(t, library_argument(&project, "m"), "-lm")
}
