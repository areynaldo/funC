# Design: extension points

The core stays small and fixed. Everything that grows the language goes through one of four doors, and each door is a table or a single node kind, never a new code path in the parser, printer or backends.

| Door | Where | Adding to it |
| --- | --- | --- |
| Node kind | `Node_Kind`, `KIND_NAMES`, `FIELDS` | A row in each table, a rule in `func.syntax` (the tree form every syntax falls back to), a case in `check` and in each backend. |
| Builtin procedure | `BUILTINS` (`check.odin`) | A row (name, arity, `on_array`), a case in `check_builtin`, a case in a backend's `builtin_value`. |
| Directive / annotation | `DIRECTIVES` (`directives.odin`) | A row (name, what it may be attached to, arity, check procedure). No node kind, no syntax change. |
| Syntax | `syntaxes/*.syntax` | A file. Kinds it doesn't spell print as the tree form. |

**Influences.** Odin (the language and its way of writing bindings), Jai (hygienic macros and metaprogramming in the same language) and Dion (Dion Systems: Ryan Fleury and Allen Webster; the program is a tree, notation is a view). See the README.

## Directives (done)

`Directive` is one node kind: `name`, `arguments`, optional `target`. Standing alone (`#assert(N > 0)`) or in front of a declaration or statement (`#name(args) decl`) is the same node, so there is one path through every pass. `unwrap` and `list_unwrapped` strip them, so passes that look for declarations by kind never see a wrapper. A directive can wrap a directive.

Planned directives, each one row:

- `#assert` (done), `#deprecated("why")`, `#link_name("c_name")`, `#export`, `#inline`, `#test`.
- Anything a plugin wants to store: an unknown directive is an error, unless a plugin registered its name as an annotation key (`register_annotation_key`, `lang/annotations.odin`). Then it is kept as data, on the declaration it is in front of, and a pass may claim it.

## Multiple results and `or_return` (done)

Done: `-> (int, bool)`, `return a, b`, `a, b := f()`, `a, b = f()`, `_` to drop one, and `return f()` forwarding. A `Type_Kind.Tuple`, one generated struct per shape (`Tuple_i32_bool`), a generated function to build it. Spelled natively in the Odin, Go, Rust, Lua and Python views; the others print the tree form. `x := f() or_return` (Odin) / `f()?` (Rust) works too.

- A procedure's `result` becomes a list (Odin's `-> (int, bool)`). One result stays one result: the list has a single item, no special case.
- The checker gives a procedure a *tuple type*: a `Type_Kind.Tuple` interned like procedure types (`type_lists` already stores counted lists of types).
- C89: one generated struct per tuple shape (`funC_Tuple_int_bool { f0, f1 }`), exactly how arrays and slices already become structs. A call used as a value is an error unless it is the right-hand side of `a, b := f()` or an `or_return` operand.
- `x := f() or_return`: a new unary-ish kind `OrReturn(operand)`. It checks that the last result of `f` is a bool or an error-like union/enum zero value, and that the enclosing procedure's last result has the same type. Backend: temporary, test, `return` of the zero values plus the failure value, running the pending defers (the same `emit_defers` the `return` statement uses).

## Macros and metaprogramming (done, first version)

The rule: **no second language.** Anything that runs or expands at compile time is written in funC, in the same syntax, in every view. Code is never built out of strings of text, except by an explicit `#meta` escape hatch.

1. **`#macro` (lang/macros.odin)**: an ordinary procedure whose call is replaced by its body, arguments put in. A body that is one `return value` is an expression macro; any other body is a statement macro, called on a line of its own. Arguments are pieces of the tree, not values (precedence is kept, and `twice(next())` calls `next` twice, as in Nim templates). Hygiene follows Jai: a macro sees the scope it is *defined* in. Variables it declares get a fresh name per expansion (`t__1`), so they can't capture the caller's. A name it uses but doesn't declare has to be one of the file's own (procedures, constants, types, imports) or a builtin; anything else is an error where the macro is written. A variable of the caller's that would hide a name the macro uses is an error at the call, not a silent capture. The way into the caller's scope is explicit: a backtick (`` `game ``, the `caller` node kind, spelled with a backtick in every view) is looked up where the macro is used, and `return` in a macro returns from the caller. Macros nest, and expand to a fixed point with a depth limit. It happens on the tree before checking (`expand_macros`), the file as written is untouched, and no compiler is needed.
2. **`#meta` (meta/meta.odin)**: a procedure that runs at build time and *prints declarations*. The program it needs (imports, and the constants, types, procedures it uses, transitively) is made the `main` of a program, compiled by the C89 backend, and run with tcc; the output is parsed as Odin-view declarations and added to the file. Each generated declaration is wrapped as `#generated("name") declaration`, so every view of the expanded program says where it came from, and pasting it into the file freezes it. Results are cached by the hash of the C that ran.
3. **Trust.** `#meta` runs native code, so it is off until the project says `meta = on` (`func.project`, lang/project.odin), and an editor never turns it on by opening a file. `meta.disable = name` skips one. A diagnostic at the `#meta` says why it didn't run.
4. **Spelling a directive.** Every syntax has one `directive` rule (`#name(args) target`), and one directive can have a rule of its own: `directive.macro = '@macro' [newline target]` makes Python write `#macro` as a decorator, and `directive.meta = '#[meta]' [newline target]` makes Rust write an attribute. The rule has the parts of `directive` without `name` (the text says which directive it is); `arguments` can be left out for directives that take none. The rule is tried before the general one when reading, so a view can give `macro` and `meta` a keyword or decorator form and leave the rest alone.
5. **The project file** (`func.project`, found by walking up from a file) is parsed by the core library, so the CLI and the language server read it identically: which views are offered (the core views rust, lua, python, go, odin and the tree form can't be turned off), extra syntax directories, `meta`, `tcc`.

Next, in the same spirit:

- **Compile-time evaluation as expressions** (`N :: #run compute(10)`, Zig's `comptime`, Jai's `#run`): run a procedure with tcc and splice the result back as a literal. Needs expression-level directives.
- **Quote instead of print**: a `#meta` that builds declarations by quoting funC code (`#code { ... }` with splices) and returning tree nodes, so it can't print nonsense. Needs a node-builder interface from the C program back to the host (or a tree serialization both sides share).
- **Reflection** (`#fields(T)`, `type_name(T)`) for generating code per type, once types are queryable as data.
- **Hygiene for names a macro uses**: look them up where the macro was defined (needs `Symbol_Id`, TODO step 2).
- Syntax macros (a user's own syntax for a construct) are `.syntax` files plus a macro: unchanged from before.

## Bindings (done, first version)

Odin's way: a binding is a package written in the language, not a generated blob and not a table in the compiler.

- **`#foreign("raylib.h") InitWindow :: proc(width: int, height: int, title: cstring) {}`** says a procedure, a struct or a constant is declared by a C header. The body is empty (every view can write that; Odin's `---` would need a new syntax part). The generated C includes the header once and writes nothing for the declaration: no prototype, no typedef, no renamed name. A second argument names the C symbol: `#foreign("raylib.h", "TextFormat") FormatInt :: proc(...)` (Odin's `link_name`). Declaring a struct or a constant is how funC learns its fields and type; the header stays the truth (raylib's `RED` is a macro, and the generated C uses it).
- **`#link("raylib")`** says what to link. The project says where things are (`include`, `libs`, `sources`, `flags`, `cc`), because that differs per machine.
- **`cstring`** is C's `const char *`. A string literal is a cstring where one is asked for, a `string` value never is (a `string` has no 0 at the end).
- **`import "vendor:raylib"`** brings in the declarations of `raylib.func` (a `.func` file, the canonical form) from the project's `packages` folders, then from `vendor/` in funC's sources (built in with `#load_directory`). Names come in as written, unqualified (a type can't be written `rl.Color` in any syntax yet). A package is ordinary funC: it can have procedures, constants, macros, even `#meta`.
- **`funC build file [-o out]` and `funC run file`** generate C89, find a C compiler (the project's `cc`, else zig, gcc, clang, cc, tcc) and link. A program that calls C is built as GNU C99 (headers are not C89 and `bool` is C99); one that doesn't stays strict C89.
- **Struct layout** is C's by construction. Foreign structs aren't redefined at all.

- **Opaque types and handles.** `#foreign("SDL3/SDL.h") SDL_Window :: struct {}` is a C struct the program only points at (`^SDL_Window`). A C handle that is itself a pointer (`typedef struct VkInstance_T *VkInstance`, `SDL_GLContext`, `HWND`) is `#foreign(...) VkInstance :: distinct rawptr`: the generated C writes the header's name, so `&instance` is `VkInstance *`, and the handle takes `nil` and nothing else. `rawptr` is C's `void *`: any pointer converts to it, and a conversion takes it back.
- **Hexadecimal numbers** (`0x20`) are kept as written in every view, because flags and keycodes are written that way in every header.
- **What comes with funC**: `vendor:raylib`, `vendor:sdl3` (windows, renderer, events, keyboard and mouse, time, OpenGL contexts), `vendor:opengl` (1.1, what the library exports), `vendor:win32` (time, boxes, cursor and keys, libraries, console), `vendor:vulkan` (instance, physical devices). They are written by hand from the C headers, covering what a small program calls; the list grows the same way, one `#foreign` line per name. System libraries are linked by the project's `flags`, because the names differ per platform (`-lopengl32`, `-lGL`, `-lvulkan-1`).

- **Variadic C functions.** `#foreign("stdio.h") #c_vararg printf :: proc(format: cstring) -> i32 {}` takes any number of arguments after the named ones, as the `...` of a C prototype does (Odin's `#c_vararg`; funC has no `any`, so the extras are checked as values C can pass: numbers, bools, pointers, enums, `cstring`, and a string literal is a `cstring`). raylib's `TextFormat` is bound this way.
- **Callbacks.** A procedure value (a named procedure or a literal) may be passed where C wants a function pointer: the call hands it over as a plain pointer, which GNU C accepts for any function type (`__stdcall`, `const void *` parameters). A program that calls C is built as GNU C99, so this is allowed.

Not yet: `#packed` and `#align(n)`, `[^]T` multi-pointers, generating a binding from a header, qualified names (`rl.InitWindow`, `rl.Color`) and import aliases (`import rl "vendor:raylib"`: a file package's declarations are merged into the file and the import is dropped, so nothing says which name came from which package, and an `Import` node holds one atom), platform conditions inside a package (`#link` of system libraries lives in the project's `flags`).

## Comments (done, first version)

Comments are part of the tree, so converting between views keeps them. They belong to the items of a list with one item per line (declarations, fields, members, statements) and come in three kinds, the way Go tells them apart:

- **Doc comment**: the comment right above a declaration, field or member, with no blank line between. `// Point is a place.` above `Point :: struct`.
- **Note**: any other comment above an item: prose on its own, a section heading, a comment above a statement. A note can be followed by a blank line, and a note and a doc comment above the same item are kept apart.
- **Trailing comment**: after the item on its line.

The comment marker is the syntax's `comment` setting, so a `//` comment in the Odin view is `;` in the tree form and `--` in Lua. A comment above the first declaration of a file belongs to the file.

Not kept yet: comments inside an expression, after the last item of a block, and in lists a syntax writes on one line (Lua fields, parameters). The tree form writes struct fields, union variants and enum members one per line so that it keeps all of them.

## Style

Taken from TigerStyle, rxi, Ryan Fleury and gingerbill, and kept only where it paid off here:

- **Full names**, qualifiers last (`bounds_checks`, `type_definitions`). Single letters only for loop counters and `a, b` in a comparison. The generator is `generator`, not `g`.
- **Data first.** Nodes are one `#soa` array indexed by `Node_Id`, children are indices, lists are count-prefixed runs in one array. No pointers between nodes, nothing to free one by one: a tree is one arena.
- **Lifetimes by arena.** The caller passes the allocator or the tree owns it; temporaries live in a scratch arena that is released when the procedure returns.
- **One path.** Parsing, printing, checking and rendering walk `FIELDS[kind]` rather than a case per node kind. A parse that fails is run again unfiltered instead of keeping a second error-reporting parser.
- **Measure, don't guess.** `odin test lang -o:speed -define:BENCH=true` and `odin test meta -o:speed -define:BENCH=true` time the phases. Counting rule attempts showed 39,000 tries for 3,300 successes in a 5 KB file, nearly all of them operator rules tried after every operand. Checking the next byte against what an operator can start with made parsing 3x faster (4.4 ms to 1.4 ms) without changing a result.
- **Long procedures** are left alone where they are one flat `switch` or table (`load_rule`, `main`, `handle`): splitting them would add names and no clarity. Anything with nested state gets split.

## Not doing (yet)

- 64-bit integers: needs a decision on `long long` in C89 (an extension). Probably `#if`-selected by a target setting once `#if` exists.
- `map`: a generated hash table per key/value pair like arrays and slices; wait for generic structs so the runtime part can be written in funC itself.
- Procedure literals and nested procedures: lambda lifting in the C89 backend (closures would be a separate feature; non-capturing literals are plain functions).

## Another spelling for a kind (`kind.name = ...`)

A syntax can write a kind a second way without the language knowing anything about it. `pipe.syntax` and
`method.syntax` do this for the call: `a |> f(b)` and `a.f(b)` are both `f(a, b)`.

    extends   = odin                                           # start from another syntax, change only what differs
    call.pipe = first ' |> ' function '(' rest*', ' ')' when first call

`first` is the first item of the list and `rest` the others. `when first call` (or `when function id`, a field name)
says when to print it this way; without `when` the spelling is only read. Only a kind that continues an
expression (a call, a selection, an index) can have one. Several `when` fields can be given (`when first id call function id`), and `unless imported` keeps a package name (`fmt` in `fmt.println(x)`) from being read as the first argument. The name after the dot is yours: nothing implements `pipe`.

The tree remembers which spelling the source used (a mark on the node, like a blank line or a comment). A view with a
spelling of that name writes the node that way again, even where its `when` would not choose it, so `a |> f()` stays as
typed. Any other view ignores the mark and writes the usual call, and the mark never changes the program. A spelling
without a `when` is only ever written where the source used it.
