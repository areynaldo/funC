# TODO

The goal is a projectional language: the tree is the source of truth. It can carry many annotations, plugins can change how it renders, and users define their own syntaxes and views.

Guiding rules:

- Store data in flat arrays indexed by `u32`. Keep hot data and cold data in separate columns.
- Invalidate whole chunks (one per top-level declaration) and rebuild them. Don't patch individual nodes.
- Node kinds are a fixed core set. Annotations are how plugins extend the language.
- A **syntax** works in both directions (parse and print) and must not lose information. A **view** is a syntax plus render passes, and only renders.
- Measure before adding more complex incremental machinery.

## 1. Core data layout

- [x] Intern names and literals as `Atom`s. Nodes no longer point into source text.
- [x] Make `Node_Kind` an `enum u8`.
- [x] Use a compact node (`kind`, `atom`, `slots: [2]u32`) stored `#soa`.
- [x] Store lists count-prefixed in `Tree.extra`. Index 0 is the empty list.
- [x] Build the reserved-word set once in `compile_syntax`, not per name.
- [x] Store diagnostics structured (`code`, span, borrowed `name`/`detail`, expectations) and format them only when shown, in `diagnostic_message`.
- [x] Node spans: `start`/`end` fields, which `#soa` stores as their own columns, so hot loops never load them.
- [x] A tree owns one arena (nodes, lists, atoms, diagnostics, and the source via `tree_allocator`), freed with `tree_reset`/`tree_destroy`. The editor resets a document's tree on every edit instead of appending to it.
- [x] A thread-local scratch arena with nesting savepoints (`scratch_begin`/`scratch_end`) for the parser, checker, syntax loader and C89 backend. Nothing in scratch outlives the procedure that began it.
- [ ] One arena per declaration chunk, once chunks exist (step 2): an edit resets one declaration, not the file.

## Tooling

- [x] Split into packages: `lang/` (core), `backends/c89/`, `cli/`, `lsp/`.
- [x] Core tests (`lang/lang_test.odin`) and backend tests (`backends/c89/c89_test.odin`), leak-checked by the test runner.
- [x] LSP server: full sync, parse and semantic diagnostics, `funC/syntaxes`, `funC/convert`, `funC/compile`.
- [x] Node smoke test for the server (`lsp/smoke_test.mjs`), including live `.syntax` reloading.
- [x] `.func` canonical format: s-expressions, as a syntax file (`syntaxes/func.syntax`, layout-free, `(unparsed "…")` for broken lines).
- [x] VS Code extension: `funcview:` virtual views, views listed by the server, **Compile to C89**, `.syntax` files with live diagnostics, `install.ps1`.
- [x] `funC` command-line tool: `check`, `print`, `c89`, `syntaxes`, `--syntaxes <dir>`.
- [ ] Exercise the extension end to end in VS Code (installed, but only the server side is covered by tests).
- [x] Comments are in the tree (`lang/comments.odin`): doc comments (right above a declaration, field or member), notes (any other comment above an item) and trailing comments, on the items of lists with one item per line. Every syntax prints them and reads them back.
- [ ] Comments in other places are still dropped: inside an expression, after the last item of a block, and anywhere a syntax writes a list on one line (Lua fields, Odin members, parameters).
- [x] Semantic tokens: the parser records tokens as it parses (rolled back with the rest of its state), linked to their nodes; names are refined by use (callees, packages, constants). Every syntax is highlighted with no grammar of its own. `.syntax` files get a TextMate grammar.
- [ ] Hover and document symbols, now that nodes have spans.
- [ ] Incremental sync instead of full sync, once declaration chunks exist (step 2).

## 2. Stable identity and declaration chunks

- [ ] Split a file into `[]Decl_Id`, where each declaration owns an immutable `Chunk` (`nodes`, `uid`, `extra`, `spans`).
- [x] A `uids: [dynamic]Node_Uid` column, separate from the hot node data (`lang/identity.odin`). `assign_uids(tree, root, previous, previous_root)` runs after a parse.
- [x] Keep uids across a re-parse: nodes match by kind at the same place in matching parents; lists are lined up as sequences (common prefix and suffix, then longest common subsequence, then same-size gaps pair up so a rename keeps its identity). The LSP keeps two trees per document and takes turns, so the old one is there to match against.
- [ ] `check` and `clone_subtree` don't give their nodes uids (generic instances have none).
- [ ] Add a `Symbol_Id` for bindings. `Identifier` stores a symbol, not text, so renaming is one write. The checker's symbol stack is the starting point.
- [ ] Re-bind names to their existing symbols in scope after a text edit.

## 3. Annotation tables

- [x] One `Annotation_Table` per key (`uids` sorted, `values`), indexed by the key's id (`lang/annotations.odin`). Values are flags, integers or texts (an atom). `annotate`, `annotation`, `remove_annotation`.
- [x] A registry where plugins register annotation keys and their value kinds (`register_annotation_key`). A key keeps its kind: registering it again with another one fails.
- [x] `Annotation_Cursor` steps through one table beside a walk: a step per node in uid order, a binary search when asked out of order. `carry_annotations(tree, previous)` keeps them across a re-parse for the nodes that kept their uid (the LSP calls it after `assign_uids`).
- [x] A directive whose name is a registered key is kept as data instead of being an error: `#owner("ana") main :: proc() {}`. The checker only holds it to the key's kind of value; `collect_directive_annotations` puts it on the declaration.
- [ ] Move comments into an annotation table (`key = "comment"`). Today they are a `comment` index on each node, into `Tree.comments`. Not done: the parser attaches comments while it parses, before nodes have uids, and a table is keyed by uid. It needs the comments held aside during the parse and attached after `assign_uids`, and a text value that can hold doc, note and trailing together.

## 4. Syntaxes loaded from files

- [x] A small `key = value` format whose parts map one-to-one onto `Syntax_Part` (`lang/syntax_file.odin`). Built-ins are embedded with `#load_directory`, user files are loaded from directories at runtime, and a name that's taken replaces the old syntax.
- [x] Check syntaxes at load time: unknown settings, kinds and fields, every field used exactly once, optional fields only inside `[ ]` and required ones outside, list separators.
- [x] Groups and per-field precedence: `field!kind` makes a kind need the syntax's group in that place (Haskell's `f (g x)`); the printer adds the group and the parser accepts it.
- [x] Empty-list text (`list*' '|'()'`) for syntaxes where an empty list would be ambiguous.
- [x] Optional parts: `[' else ' otherwise]`, with an absent spelling (`[result ' ' else 'void ']`). The parser backtracks out of a group that parsed but doesn't fit what follows.
- [x] Precedence from the core (`PRECEDENCE`): the loader works out where each syntax needs the group, from which rules are open at either end. Syntax files only spell operators. `group` defaults to `'(' ')'`.
- [x] A kind a syntax doesn't spell falls back to its tree form (`func.syntax`), so a new syntax can start small.
- [x] Longest-match symbols: `<` doesn't match the start of `<-`, `=` not the start of `==`. Words from every written text (absent spellings, separators) are reserved.
- [x] `:number` atoms.
- [x] Blank lines: a `spacing` setting puts blank lines around procedures, and a blank line typed anywhere else is kept (a `Blank_Before` flag, its own SoA column), at most one. A blank line that spacing would print anyway is not recorded, so trees round-trip exactly.
- [ ] Add a `.Annotation` syntax part (a key plus an optional template) that prints the annotation if present and parses it if it appears.
- [ ] Report ambiguous syntaxes at load time: two rules that can start the same way in the same place, or a print that doesn't parse back. A cheap version: print a sample tree and parse it back when loading.
- [ ] Add a lexer pass into SoA tokens (`kind`, `start`, `atom`) so backtracking only resets a token index.
- [x] First-byte sets per kind (`compute_first_bytes`), so `parse_kinds` skips kinds that can't start with the next byte. A kind that is skipped also skips its "expected" notes, so a parse that reports anything is run again unfiltered: the messages are the same as before. About 30% faster.
- [x] Parsing: a rule's first byte and, for operators, the byte after its left operand (`Syntax.first`, `Syntax.follow`) decide whether to try it. A 5 KB program took 39,000 rule attempts for 3,300 nodes; now 3,700. Parse time 4.4 ms -> 1.2 ms (`odin test meta -o:speed -define:BENCH=true -define:ODIN_TEST_NAMES=meta.bench_pipeline`). A memo of failed rules was tried and got 0 hits on the showcase in all 9 views, so it was left out: try one again only if a syntax makes the attempts per node climb (the `func` view is highest, about 17 per node, against 4 to 6 in the others).
- [x] `column()` scans back to the line start, but only once per list item in indentation layouts: measured, not worth caching.
- [x] A list printed with a separator before every item (`list+' '`), so the `.func` and Lisp forms of a call with no arguments don't end in a space.

## 5. Parser errors

- [x] Collect everything that would have been accepted at the furthest position (`expected`, up to eight), and report what was found there (`expected X or Y, found Z`).
- [x] A failure that had to skip a line break is reported at the end of the line it left.
- [x] Rank expectations: what would only have continued a complete expression (an operator, `(`, `.`) is shown only when nothing else was expected, and can't push a real expectation out of the list.
- [ ] Name the rule that failed (`in this call: expected …`), using the innermost rule that was active at the furthest position.
- [ ] Recover inside a line, not just per line: resynchronize at a closing literal such as `)` and keep the rest of the node.
- [ ] A secondary label pointing at the opening `(` of an unclosed group.

## 6. Semantics

- [x] Name resolution over a flat scope stack (`lang/check.odin`): undefined names, duplicates, unknown packages and members, calling a non-procedure, argument counts, procedures used as values, calls used as values.
- [x] Types (`int`, `bool`, `string`), typed parameters and results, every expression's type in `tree.types`. Errors for operands, conditions, assignments, arguments, returns, and a result missing on some path.
- [ ] Use before declaration at file scope: variables are visible from where they're declared, unlike procedures.
- [x] Warnings: `Diagnostic.severity`, kept in `tree.warnings` apart from the errors (so "no diagnostics" still means the program is fine). Unused local variables and unused imports (a flat import is used by anything of it that is used); not for `_names`, parameters, loop variables or generic instances. The CLI prints them after the errors, the language server publishes them as warnings.
- [ ] More warnings: unused parameters and file-scope names, assignments that are never read, `#deprecated`.
- [x] Packages written in funC: `import "vendor:name"` (lang/packages.odin), from `packages` folders in func.project or `vendor/` in the sources.
- [ ] Move `core:fmt` out of `KNOWN_PACKAGES` into a package too (needs variadic procedures).

## 6b. Language features

- [x] Types as `u32` ids into a `#soa` table in the tree (`lang/types.odin`): primitives, arrays, `#soa` arrays, slices, pointers, procedures, structs, unions, enums, bit_sets, distinct types, aliases.
- [x] Untyped literals take the type their context asks for (a hint passed down while checking), so `x: f32 = 1` and `x * 2` need no casts.
- [x] Generic procedures by instantiation (`lang/check_generics.odin`): a call binds each `$T` from its arguments and checks a copy of the declaration. Instances live in `tree.instances`, not in the file.
- [x] Implicit conversions (a value stored in a union) are recorded per node in `tree.targets`; what a call is, in `tree.calls`.
- [x] A declared type's fields and members are resolved after all type names, and constants before types, so any order works at file scope.
- [x] Slice literals: the elements go in an array declared at the top of the procedure (C89), the slice points into it. `nil` is the empty slice.
- [x] `[dynamic]T` with `append`, `pop`, `clear`, `len`, `cap`, `make`, `delete`, literals; indexing and slicing like a slice.
- [x] `Allocator`: all zero is the heap; `arena_allocator`, `arena_reset`, `arena_destroy`; passed to `new`, `make`, `free`, `delete`.
- [x] `context` (`context.allocator`, `context.user_ptr`): what `new`, `make`, `free`, `delete`, `append` and maps use when given no allocator, and what a dynamic array or map that was never given one adopts when it first grows. One global in C; a block that assigns to it saves it and puts it back by any way out (the same list as `defer`). `heap_allocator()` is explicit now, not the zero allocator, and `context` is a reserved name.
- [ ] Allocators written in funC (a procedure type for allocate and release), `context.temp_allocator`, a thread-local context.
- [x] `reserve`, `resize`, `inject_at`, `ordered_remove`, `unordered_remove`, `append` of several values. Builtins are one table (`BUILTINS`: arity, `on_array`) shared by the checker and backends.
- [ ] `append` of a slice (`append(&a, ..items)`).
- [x] Directives: one node kind (`#assert(x)` alone, `#name(args) decl` attached), one registry (`DIRECTIVES`, `lang/directives.odin`). See [DESIGN.md](DESIGN.md).
- [x] `#macro` (lang/macros.odin): procedures expanded by substitution on the tree. Hygienic: a macro sees the scope it was written in, what it declares gets fresh names, and a backtick (`` `name ``, kind `caller`) reaches the caller's variable on purpose; a free name or a caller local that hides a global the macro uses is an error. Expression and statement forms, nesting. See [DESIGN.md](DESIGN.md).
- [x] `#meta` (meta/meta.odin): a procedure compiled with the C89 backend and run by tcc at build time; what it prints is parsed as declarations and tagged `#generated("name")`. Cached by the hash of the C. Off unless `meta = on`.
- [x] `func.project` (lang/project.odin): views offered, extra syntax directories, `meta`, `meta.disable`, `tcc`. Read by the CLI (`--meta` forces metaprograms on) and the LSP (per document, live when the file is edited).
- [x] `funC expand <file> [<syntax>]`: the program with macros expanded and generated declarations in place.
- [ ] `#meta` still prints text (Odin declarations): the metaprogram should build code values instead (quote, splice, insert) with no string codegen, the same hygiene as `#macro`.
- [ ] `#run` in expressions (compile-time values), `#code` quoting for `#meta`, reflection (`#fields`), macro-name lookup at the definition site (needs `Symbol_Id`).
- [ ] Spans of expanded nodes all point at the call (or the `#meta`); a macro's own mistakes show there. Map them to the macro body with a "in this expansion of" note.
- [ ] An editor view of the expanded program (a virtual document), and `func.project` per-file narrowing (`#views(...)`).
- [x] Bindings: `#foreign("header.h"[, "c_name"])` on procedures, structs and constants, `#link("lib")`, `cstring`, constant struct initializers at file scope. `vendor/raylib.func` binds raylib; `examples/flappy` is a game made with it. See [DESIGN.md](DESIGN.md).
- [x] `funC build` and `funC run`: C89 -> zig/gcc/clang/tcc -> executable, with the project's `include`, `libs`, `sources`, `flags`, `cc`.
- [x] Bindings: `vendor:sdl3`, `vendor:opengl` (1.1), `vendor:win32`, `vendor:vulkan` (instance), `rawptr`, foreign handles (`distinct rawptr`), hexadecimal literals, `nil` for `cstring`.
- [x] Bindings: variadic C functions (`#foreign(...) #c_vararg printf :: proc(format: cstring) ...`, raylib's `TextFormat`), callbacks into C, raylib fonts (`LoadFont`, `DrawTextEx`, `MeasureTextEx`), clipboard, typed characters (`GetCharPressed`), more keys and window calls: what a text editor needs.
- [x] Qualified names and import aliases (`import rl "vendor:raylib"`, `rl.InitWindow`, `rl.Color{...}`, `rl.Kind.Value`): `Import` has an optional alias child, `QualifiedType` is the type form, and `resolve_packages` tags each declaration with its package (`tree.packages`). A symbol knows its package: with an alias a name is reached only as `rl.Name` (and by the package's own code, which looks in its own package first); without one it is flat as before and `raylib.Name` works too. C has one namespace, so two non-`#foreign` declarations of one name are refused even from different packages. Unknown members name the package and the closest member.
- [ ] A `core:` package still puts `name_` in front of what it declares (`strings_contains`); moving `strings` and `os` to tagged declarations would drop that convention.
- [ ] Bindings: bigger coverage (SDL audio and gamepads, Vulkan devices and swapchains, GL 3+ through a loader), `#packed`, `#align`, platform conditions in a package. A header-to-binding generator (an Odin program that reads the header and writes the `.func`) is the way past hand-written coverage.
- [ ] A text editor in funC as the next large test of the language: gap buffer or piece table, raylib font drawing, undo, a funC-written lexer for highlighting.
- [ ] More directives: `#deprecated` (needs warning severity), `#link_name`, `#foreign`, `#packed`, `#align`, `#test`.
- [x] Multiple return values (a generated struct per result shape).
- [x] `or_return`, procedure literals, `cast(T, x)`, callbacks into C, `map[K]V`, `for key, value in map`, variadic parameters (`..T`), character literals and `rune`, `else if`.
- [x] `core:strings` and `core:os` (files, environment) written in funC in `vendor/`: a package imported as `core:name` is used as `name.member`, and its declarations carry `name_` in front.
- [x] `funC test`: `#test` procedures with `expect` and `expect_equal`.
- [x] Bindings are `.func` files (the canonical form) in `vendor/`.
- [x] Generic structs and unions (`Pair :: struct(A: typeid, B: typeid)`, `Buffer :: struct(N: int)`, `Maybe :: union(T: typeid)`; used as `Pair(i32, f32)`), after Odin's checker: instances are interned by (template, bindings), an instance links to its template, it is entered before its fields are resolved (so `next: ^Node(T)` works), a template has no type, instances are named as written (`Pair(i32, f32)`) and are `Pair__0` in C. A generic procedure can take `Pair($A, $B)` (matched by template, then argument by argument) and `Buffer($N)`. See `lang/check_generics.odin`.
- [ ] Generic procedures with explicit `$T: typeid` parameters, `where` clauses, generic aliases (`Vec :: Pair(f32, f32)`), inferring `Pair{1, 2.5}`, more than 4 parameters.
- [x] Named fields in literals (`Point{y = 1, x = 2}`, `FieldInit`), in any order; a literal helper per field order in C89.
- [ ] `using`, implicit `.Member` selectors, enum names when printing.
- [ ] Local constants and types, nested procedures, procedure literals.
- [x] `i64` and `u64`, which C89 only has as an extension: a typedef behind `__extension__` (GCC, Clang) or `__int64` (MSVC), literals built from two halves, a helper to print them.
- [x] `string` is Odin's: bytes and a length, no 0 at the end. `len`, `s[i]` (a `u8`), `s[a:b]`, `==` `<` and friends, `for b in s`.
- [x] A syntax names the primitive types its own way (`type.f64 = double`); parsing maps them back.
- [ ] Strings: runes (`for r in s` over UTF-8), `string` conversions, concatenation.
- [x] Every built-in syntax spells every kind itself (`test_no_view_falls_back_to_tree_form`); `caller` too, with a backtick everywhere.
- [ ] Report errors inside an instantiated generic once, not once per instance.

## 6c. Views as data

- [x] Directive spelling per syntax: `directive.macro = '@macro' [newline target]` (Python writes decorators, Rust `#[macro]`).
- [x] Another spelling of an existing kind, from the syntax file alone: `call.pipe = first ' |> ' function '(' rest*', ' ')' when first call`. `first`/`rest` parts, several `when` guards, `unless imported`, read-only spellings (no `when`). Only kinds that continue an expression can have one. `pipe.syntax` and `method.syntax` are the proof: no core feature behind either.
- [x] `extends = <syntax>`: start from another syntax's rules, settings, skins, directives and spellings, and say only what differs. Loaded after the ones that stand alone.
- [x] The tree marks which spelling a node was written in (`Node.spelling`), so a view with a spelling of that name writes it that way again, and any other view ignores the mark.
- [x] The canonical `.func` keeps the mark: `(call ...)~pipe` (`spelling_mark = ~`), only where the writer chose a spelling the view would not have chosen itself.
- [ ] A macro expansion drops the mark.
- [ ] Report two spellings that read the same text, at load time.
- [x] GDScript view; `funC.viewAs.gdscript` in the VS Code extension.
- [ ] Typed variables in every view: the C view prints `auto` for an inferred type, other views drop it. Decide whether inferred types are filled in when printing.

## 7. Backends

- [x] C89 (`backends/c89/`): prototypes first, file-scope initializers inlined down to constant expressions, a nested scope per local variable (C89 has no declarations after statements), every operation parenthesized, `long` for int, a `{data, length}` struct for strings, printing by type, names that collide with C get a `_`. [examples/fizzbuzz.func](examples/fizzbuzz.func) builds with `-std=c89 -pedantic -Wall -Wextra -Werror` and runs.
- [x] Tests that build the output as strict C89 with a C compiler when one is on the PATH, run it and compare what it prints (`backends/c89/features_test.odin`).
- [x] Arrays, slices, `#soa`, unions, literals and generics become structs and generated functions, declared in the order C needs; every local and parameter is `(void)`-ed so `-Werror` never trips on an unused one.
- [x] The generated C builds with `-std=c89 -pedantic -Wall -Wextra -Werror` whatever the program leaves unused (`funC_keep` mentions every static name), and a local made from the one it hides (`n := n * 2`) reads the old one. Both found by `fuzz_pipeline`.
- [x] `i32` and `u32` are exactly 32 bits on every platform (`funC_i32`, `funC_u32`, from `limits.h`): `long` is 64 bits on Linux and macOS, so a `u32` checksum didn't wrap there. Found by running CI's steps in a Linux container.
- [ ] `int` is `long`: 32 bits on Windows and 64 on Linux, so an `int` handed to a C function that takes `int` can warn. Decide what `int` is.
- [ ] A small backend interface (`generate(tree, root, diagnostics) -> text`) once there is a second backend.

## 8. Render output

- [x] `render_tree` gives `Render { text, runs, by_node, lines }` (`lang/runs.odin`); `print_tree` is the same printer without the bookkeeping.
- [x] `runs`: `{start, end, node, parent}` in print order. `node_at` (cursor to node) is a binary search plus a walk up the parents; `node_range` (node to range) is one array lookup.
- [x] `lines`: line start offsets; `offset_position` gives line and byte column (UTF-16 only at the LSP boundary).
- [ ] Use it in the LSP: hover, go to definition and selection ranges in a *view* (the virtual documents).
- [ ] `decorations`, and a syntax part in each run (for annotations and highlighting by part).

## 9. Views and plugins

- [ ] Define `View { syntax, passes, hidden annotation keys }` as data, loadable from a file.
- [ ] Define the plugin pass contract: `proc(chunk, annotations, render)`, which reads flat arrays and only appends decorations.
- [ ] Run passes in a fixed order, batched across all dirty declarations.
- [ ] Cache renders keyed by `(decl, decl_version, annotation_version, view_id)`. The file is the concatenation of cached renders.

## 10. Operations

- [ ] Add a command buffer of `Op { kind, decl, node, arg }`, covering both tree edits and annotation set/remove.
- [ ] Apply a batch, mark the affected declarations dirty, rebuild their chunks, and re-render them.
- [ ] Undo: keep old chunks, plus small undo deltas for the annotation tables.

## 11. LSP

- [x] A canonical format on disk (`.func`). Each projection is a virtual document.
- [ ] `didChange`: map the edit to the declaration whose span covers it, re-lex and re-parse that declaration only, and fall back to the whole file if the edit crosses a declaration boundary.
- [ ] Hover and go-to-definition using `runs` and the checker's symbols.
- [ ] Map decorations onto LSP features: semantic tokens (styles), inlay hints (inline annotations), code lens / code actions (actions), folding ranges (hidden nodes).
- [ ] Formatting is a reprint. Rename and code actions are ops, returned as re-rendered declaration text.

## 12. Later

- [ ] A custom client or VS Code webview for views the LSP can't express (tables, diagrams, widgets).
- [ ] Plugin isolation (DLL, then maybe wasm), once the pass contract has stopped changing.

## 13. Production readiness

What it takes before real programs depend on it. Most of this is measured, not built.

Done:

- [x] Tests: 73 in `lang`, 15 in `backends/c89` (built and run with a C compiler as strict C89), `meta`, `build`, `lsp`.
- [x] Fuzzing, all seeded and replayable (`-define:FUZZ_SEED=n -define:FUZZ_ITERATIONS=n`; a failure prints the seed and keeps the input in the temp folder):
  - `lang/fuzz_test.odin`: every program in every syntax, damaged (bytes, pieces, scraps, word swaps), parsed with and without the memo, checked, printed and parsed again; random noise; nesting thousands deep. Time and memory bounded per input.
  - `lang/fuzz_syntax_test.odin`: damaged `.syntax` files (including `when`, `unless`, `extends`, `directive.`): refused with a message, never a crash or a hang, and one that still loads can read and write a program.
  - `backends/c89/fuzz_test.odin`: damaged programs through macros, the checker and the backend; every program that checks must come out as C a compiler takes as strict C89. It found four bugs: a variable made from the one it hides, unused procedures under `-Werror`, `x / 0`, and a value used as a statement.
- [x] Profiling: `funC profile <file>` times parse, expand, check, C89, print and render, and the printing of every view, with memory use; build with `-define:PROFILE=true` for the zones inside the parser, macro expansion and syntax loading. `budget_test.odin` holds the parser to a number of rule attempts per node in every syntax.
- [x] The compiler runs in a browser (WebAssembly, two imports), with the playground over every pair of views.
- [x] A language reference (`docs/REFERENCE.md`) and design notes (`DESIGN.md`).

Left:

- [x] CI (`.github/workflows/ci.yml`): every test, the tools, the browser build and the examples as strict C89 on each push; a long fuzz (four seeds, front end, syntax files and the way to C89) every week, which uploads the input that failed.
- [ ] Keep the inputs that failed as test data (`lang/testdata/`), once there are some.
- [ ] Fuzz the LSP: random edit sequences against `didChange`, and the identity matching (`assign_uids`).
- [ ] Differential testing: run the same program as C and compare with the Odin compiler's output where Odin is installed.
- [ ] A benchmark that runs in CI and fails on a regression (parse speed, rule attempts per node, memory per node).
- [x] The wasm build is in CI. [ ] The playground's all-pairs matrix (a Node script) isn't yet.
- [ ] A list of what is not supported yet that is in plain words in the error messages (maps, multiple returns, generic structs, `using`): every unsupported feature is a diagnostic, never wrong C. Fuzz for it.
- [x] `VERSION` and `FORMAT` (`lang/version.odin`, `funC version`): FORMAT changes when the `.func` text or the syntax file format would read differently.
- [ ] A migration for a FORMAT change (nothing has needed one yet).
- [x] `release.ps1`: tests, optimized CLI, language server, browser module and the extension, zipped into `dist/`.
- [ ] Sign and publish the release; publish the extension; freeze the `func.project` keys.
- [x] Nesting is limited to `MAX_NESTING` (400): past it the parse stops with "nested too deeply" (a browser's stack overflowed at about 2000).
- [x] Python writes a new variable as `var x = 1`, and the test says so.
- [ ] Reload `func.project` when it changes on disk (the LSP reads it on open).
