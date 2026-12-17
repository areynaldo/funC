# Style

How code in this repository is written, by people and by agents. The model is rxi's code (`map`, `log.c`,
`microtar`, `vec`, `json.lua`, `lume`, `classic`, `lite`), the Handmade habit of knowing what the machine does, and
data-oriented design. Where this file is silent, copy the code next to you.

The short version: **plain data, flat procedures, full names, small steps, no ceremony.**

## 1. Shape of the code

- **Flat.** Few layers. A procedure calls helpers; helpers do not call back up. If you need three files to follow one
  idea, there are too many.
- **Small steps.** Most procedures are 5 to 25 lines and fit one screen. A procedure over about 40 lines is a list of
  steps; split it at the steps. `switch` over a node kind may be long because each case is short.
- **Early out.** Check, return, move on. Nesting deeper than three levels means something wants to be its own
  procedure or an early `continue`.
- **Declare near use**, never in a block at the top (Odin allows it; C89 output cannot, which is the backend's job, not
  yours).
- **Direct.** Call the thing that does the work. No factories, builders, visitors, managers, handlers, interfaces
  with one implementation, or "service" structs. A function pointer appears only where behaviour must truly be swapped
  (microtar's read/write/seek is the model).
- **No cleverness to save a line.** One obvious way to read a line is worth more than one fewer line.

## 2. Names

- **Full words for every variable, parameter and field**: `parser`, `statement_node`, `first_child`,
  `opened`, never `p`, `stmt`, `fc`, `o`. A reader should not need the declaration to know what it is.
- The only short names allowed: loop counters `i`, `j` over plain integers (prefer `for item in items`), and `a`/`b`
  in a two-argument compare.
- `snake_case` for procedures, variables and fields. `Pascal_Case` for types, as Odin does.
  `SCREAMING_CASE` for constants and tables.
- **A procedure is a verb or a question**: `parse_rule`, `unclosed_bracket`, `names_import`, `is_integer`.
  A type or field is a noun.
- Public names carry the module as the package, not as a prefix (`lang.parse`, not `lang.lang_parse`). In C and Lua
  output or bindings use the rxi style: module prefix, `snake_case` (`funC_keep`, `mtar_read`).
- A trailing `_` marks the real implementation behind a thinner wrapper (`map_get_`). Use it rarely.
- No abbreviations a newcomer would have to look up. `index`, `count`, `length`, `capacity`, `position` are fine;
  `idx`, `cnt`, `len` (as a variable), `cap`, `pos` are not.

## 3. Data first

Decide the data before the code. The code is whatever moves it.

- **Plain structs, public fields.** No getters, setters, opaque handles or inheritance. Callers read and write fields.
- **Struct of arrays for anything there are thousands of.** The tree is `#soa` for a reason: a pass that only reads
  `kind` should touch only `kind`.
- **Indices, not pointers**, between things that live in an array (`Node_Id`, interned atoms). They are half the size,
  survive growth and serialize as they are. Index 0 means none.
- **One arena per lifetime.** Allocate from the arena that dies with the data (`virtual.Arena` per tree, the temp
  allocator for a frame or a request). Do not `free` individual nodes. Reserve address space generously and commit as
  you go; never copy a growing array when a reservation would do.
- **Transform as little as possible.** Do not convert a thing to another shape, work on it, and convert it back. Read
  the stored form directly. If two passes want the same shape, store that shape once.
- **Count the cache lines.** Hot data is small, packed and walked in order. Keep cold data (comments, spellings, source
  text) out of the hot rows. Prefer a lookup table of bytes to a branchy test (the parser's `starts` and `lead` sets).
- **Batch.** One loop over all items beats many calls on one item.
- **Measure before you tune and after.** Use `funC profile`. A change made for speed states the number it moved in
  the commit message; a change that did not move a number comes out.
- **No hidden allocation.** A procedure that allocates takes the allocator or says so in its first comment line.

## 4. Errors

- **Return a value, not an exception.** Odin: a second `bool` or `Error` result, checked at once.
  C and the generated code: `0` is success, a named constant or `-1` is failure.
- **Check right after the call**, return early, no `else` after a return.
- **One cleanup path** per procedure (`defer`, or one `fail:` label in C).
- **No panics for input from the user.** Bad programs and bad syntax files produce diagnostics with a position, the
  rule that was open and the bracket never closed. Panics and `assert` are for broken invariants of our own code.
- **A message says what is wrong in the user's spelling**, then what was expected, then where. See `diagnostic_text`.

## 5. Comments

- Odin: `//`. C: `/* */`, as rxi does. Lua: `--`. Always plain text, one thought, lowercase start unless a sentence.
- **A file opens with what it is** in two or three lines (see the top of `statements.odin`).
- **A procedure gets a one-line comment above it when its name does not say it all.** The comment gives the reason or
  the shape (`// the deferred statements from `mark` on, the latest first`), never a restatement of the code.
- **Step labels** inside a longer procedure are good: a short comment above each block, as in microtar
  (`/* Save header position */`).
- No banners, no ASCII art, no changelog or author comments, no commented-out code (git remembers).
- Comments are hand-wrapped at about 120 columns here (80 in C and Lua that are meant to be dropped into other projects).
- Say **why**. The code already says what.

## 6. Layout

- **Tabs** in Odin, as `odin fmt` writes them. **Two spaces** in C and Lua we generate or ship.
- Opening brace on the same line. A one-line guard is fine: `if node == 0 do return`.
- Lines at about 120 columns in Odin; wrap at an operator or after a comma, never in the middle of a name.
- One blank line between procedures. Two only to separate big sections of a file.
- **Align related things** when it makes a table readable (`case`s that return strings, constant tables, spelling
  lists). Do not align ordinary statements.
- **Order inside a file**: what it is, imports, types, constants, then procedures with the entry points first and
  helpers after, or helpers first where the language needs it. Keep one idea per file; a file of about 300 to 800 lines
  is normal.
- Imports: standard library, blank line, our own packages.
- Odin: `package` name matches the folder. Prefer `#partial switch` with a `case` per kind over chains of `if`.
  Use `or_return` and `or_continue` over repeated checks. Use `defer` for cleanup right under the acquire.
- Use `#soa`, `#no_bounds_check` and `@(optimization_mode=...)` only where a measurement asked for them.

## 7. Dependencies and abstraction budget

- Core: no dependency beyond Odin's `core:` and `vendor:` libraries. A new dependency needs a reason in the commit.
- Do not add an abstraction for the second use. Add it at the third, when the shape is known, and then name it for
  what it is.
- Do not add options, flags or knobs nobody asked for. Do not add compatibility shims for code that does not exist.
- Generated and bound code (the C89 backend output, `include/funC.h`) is C89, two spaces, rxi style: `static` helpers
  with no prefix, public names prefixed, plain structs, return codes.

## 8. Tests

- A test is a short procedure with a name that says the claim: `test_int_is_only_a_spelling`.
- Test the behaviour a user could see (print then parse gives the same text; this program gives these diagnostics),
  not the layout of the implementation.
- A bug found by fuzzing gets a plain test with the smallest input that failed, and the fuzz seed in the commit.
- Generated C must compile as `-std=c89 -pedantic -Wall -Wextra -Werror`. That is a test, not a hope.

## 9. Commits

- First line: what changed, in the plain words a user of the language would use. No prefixes, no trailing period.
- Body: why, and the number when speed was the point (`about 100 attempts per 100 nodes, was up to 1700`).
- Only `git add` the files you mean. Never commit the user's own untracked drafts.

## An example

Not like this:

```odin
process_node :: proc(ctx: ^Ctx, n: Node_Id, o: ^int) -> bool {
	if n != 0 {
		nd := ctx.t.nodes[n]
		if nd.kind == .If {
			if nd.slots[0] != 0 {
				// handle the if
				return handle_if(ctx, nd, o)
			}
		}
	}
	return false
}
```

Like this:

```odin
// `if` as C; its condition has been checked already
if_statement :: proc(generator: ^Generator, statement_node: lang.Node_Id) {
	node := generator.tree.nodes[statement_node]
	condition, body, otherwise := lang.Node_Id(node.slots[0]), lang.Node_Id(node.slots[1]), lang.Node_Id(node.slots[2])
	line(generator, "if (%s)", value(generator, condition, true))
	block(generator, body)
	if otherwise == 0 do return
	line(generator, "else")
	block(generator, otherwise)
}
```

Full names, one step per line, early return, the data read straight from the tree.
