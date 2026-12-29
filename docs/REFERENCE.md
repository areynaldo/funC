# funC

A projectional programming language: programs are stored as a syntax-independent tree, and each person reads and edits them in the syntax they prefer. Syntaxes are user-defined data files that both parse and print, so switching notation never changes the program.

Written in [Odin](https://odin-lang.org/), with a language server, a VS Code extension and a C89 backend.

## Example

The same program, stored once as [examples/fib.func](../examples/fib.func), in two of the eight built-in views:

```text
def fib(n: int) -> int:                    fib (n :: int) -> int = do
    if n < 2:                                  if n < 2 then
        return n                                   return n
    return fib(n - 1) + fib(n - 2)             return fib (n - 1) + fib (n - 2)

def main():                                main = do
    fmt.println("fib(20) =", fib(20))          fmt.println "fib(20) =" (fib 20)
```

Edit either one and the tree changes. Every other view prints from that tree, and `funC c89` compiles it to C.

## Features

- **Errors that explain themselves.** Rust-style: the line, the mistake underlined with a label, and a suggestion when a name was probably misspelled (`a similar name exists: \`fib\``). Colored on a terminal, plain in the editor's hover.

```
error[F0003]: `fib2` is not defined
  --> examples/zoo.func:10:12
   |
10 |     return fib2(n - 1) + fib(n - 2)
   |            ^^^^ not found in this scope
   |
   = help: a similar name exists: `fib`
```
- **User-defined syntaxes.** A short `.syntax` file per notation, with one rule per node kind ([c.syntax](../syntaxes/c.syntax) documents the format). Each can spell the primitive types its own way (`type.f64 = double` in C, `float64` in Go, `Double` in Haskell); the tree keeps `f64`. There are ten built in: the tree form, Odin, Lua, Python, GDScript, Go, Rust, C, Haskell and Lisp.
- **Comments are part of the tree.** A doc comment (right above a declaration, field or member), a note (any other comment above an item) and a trailing comment all move between views, each written with the syntax's own marker (`//`, `#`, `--`, `;`).
- **Hygienic macros and metaprograms.** A `#macro` is a procedure whose call is replaced by its body. It sees the scope it is *defined* in, what it declares can't clash with the caller's, and a backtick (`` `game ``) reaches the caller's variable on purpose. A `#meta` procedure runs at build time and adds declarations (`meta = on` in `func.project`). A syntax can spell a directive its own way (`directive.macro = '@macro' [newline target]`). See [Design](../DESIGN.md).
- **Runs in the browser.** The parser, printer, checker and C89 backend build to WebAssembly (`odin build web -target:js_wasm32`). The [playground](https://areynaldo.com/func/editor/) shows one program in any view, or as C89, as you type.
- **Conversion loses nothing.** The loader checks that every rule uses each field exactly once. Precedence lives in the core, so each syntax gets its parentheses right without spelling them out. Typed blank lines are kept, and lines that don't parse are stored as typed instead of being dropped.
- **A typed language shaped like Odin.** See [Language](#language). A checker reports errors in words that read the same in any syntax, such as `adding needs two ints, got an int and a bool`.
- **C89 backend.** The generated C builds with `-std=c89 -pedantic -Wall -Wextra -Werror`, and everything above has a plain C89 spelling (arrays, slices, unions and generics included).
- **Editor support.** A language server and VS Code extension with:
  - editable views of a `.func` file in any syntax;
  - live diagnostics;
  - semantic highlighting for every syntax, including ones you write;
  - `.syntax` files that reload as you edit them.

## Language

[examples/showcase.func](../examples/showcase.func) uses all of it; in the Odin view it starts like this:

```odin
Point :: struct {x: int, y: int}
Shape :: union {Circle, Rectangle}
Flags :: bit_set[Flag]
maximum :: proc(a: $T, b: T) -> T { ... }

total += numbers[i]
for number in numbers { ... }
switch value in shape { case Circle: ... }
```

| | |
|---|---|
| Types | `i8` `i16` `i32` `i64`, `u8` `u16` `u32` `u64`, `f32` `f64`, `bool`, and `string` (bytes and a length, like Odin's: `len`, `s[i]` is a `u8`, `s[a:b]`, `==` and `<`, `for b in s`); `[N]T`, `[]T`, `[dynamic]T`, `#soa[N]T`, `^T`, `Allocator`, `proc(T) -> U`; `struct`, `union`, `enum`, `bit_set`, `distinct`, and names for the types above (`Callback :: proc(int)`) |
| Values | Literals that take the type asked of them (`x: f32 = 1`), `Point{1, 2}`, `[3]int{...}`, `[]int{1, 2}` (lives to the end of the procedure), `[dynamic]int{1, 2}`, `Flags{Flag.A}`, `&x`, `p^`, `p.x` through a pointer, `a[i]`, `a[low:high]`, `T(x)` conversions, `nil` |
| Statements | `x: T`, `x: T = v`, `+=` `-=` `*=` `/=`, `for i in a..<b` / `a..=b`, `for x in collection`, `switch` (no fall through), `switch v in union_value`, `break`, `continue`, `defer`, `#no_bounds_check { }` |
| Generics | `proc(a: $T, b: T) -> T` and `^$T`, `[]$T`: instantiated per call, one C function each |
| Memory | `make([]T, n)`, `make([dynamic]T, capacity?)`, `append(&xs, x)`, `pop(&xs)`, `clear(&xs)`, `len`, `cap`, `new(T)`, `free(p)`, `delete(xs)`. `new`, `make`, `free` and `delete` of a slice take an allocator as a last argument: `heap_allocator()` (the default) or `arena_allocator(bytes)`, emptied by `arena_reset` and freed by `arena_destroy`. A dynamic array remembers its allocator; an arena that fills up ends the program |
| Built in | `incl`, `excl`, `fmt.print`, `fmt.println` |

Also there: multiple results (`-> (int, bool)`, `a, b := f()`), `or_return`, procedure literals (`proc(x: int) -> int { ... }`, no captures), `cast(T, x)`, `map[K]V` (`make`, `m[k]`, `k in m`, `delete_key`, `for key, value in m`), variadic parameters (`rest: ..int`, a slice inside, any number of arguments at the call), character literals (`'a'`, a `rune` is an `i32`), `else if`, and `funC test` for `#test` procedures. `#view("table", "caption")` in front of a declaration is metadata for an editor (the web editor shows it as a table); it changes nothing in the program. A string is read as bytes and back with `string(bytes)`, `cast([]u8, text)`, `string(c_text)` and `cstring(&bytes[0])`.

Libraries written in funC live in `vendor/`. `import "core:strings"` and `import "core:os"` bring in `vendor/strings.fodin` and `vendor/os.fodin`; they are used as `strings.contains(text, "a")` and `os.read_entire_file(path)`. A package like that names what it declares `strings_contains`, and `strings.contains` reads that name: this is how two packages can have a `contains` each. `strings` has `index`, `contains`, `has_prefix`, `has_suffix`, `count`, `split`, `join`, `concatenate`, `trim_space`, `to_upper`, `replace_all`, `decode_rune`, `rune_count` and more; `os` has `read_entire_file`, `write_entire_file`, `append_to_file`, `exists`, `remove`, `rename`, `get_env` and `exit`. What allocates uses the heap (no allocator argument yet).

Also there: generic structs and unions (`Pair :: struct(A: typeid, B: typeid)`, `Buffer :: struct(N: int)`, used as `Pair(i32, f32)`; a procedure can take `Pair($A, $B)`), import aliases (`import rl "vendor:raylib"`, then `rl.InitWindow`, `rl.Color{...}`), `context` (`context.allocator` is what `new`, `make` and `append` use when given none; assigning to it lasts to the end of the block), and warnings for unused variables and imports.

Not there yet: `using`, custom allocators written in funC, `when`, `append` of a slice. A pointer into a dynamic array (`xs[:]`, `&xs[i]`) is stale after it grows, as in Odin. Integers are *at least* as wide as their name: C89 has no exact sizes.

Every view prints and reads these. The Odin view spells all of them; the other views spell what they did before and write the rest in the tree form (`(index xs i)`), except where that would read wrong.

## Design

- **Data-oriented core.** Nodes live in flat `#soa` arrays indexed by `u32`, with hot fields (kind, atom, slots) apart from cold ones (spans, flags). Names are interned. Types, implicit conversions, call kinds and highlighting tokens are side tables, not node fields. A type is a `u32` into one `#soa` table, so two types are equal when their ids are.
- **Cache-friendly C.** An array is a struct around a C array, so it copies, passes and returns by value like in funC. A slice is a pointer and a length. `#soa[N]T` is one array per field, so a loop over one field reads contiguous memory. Indexing is bounds-checked by one generated function, off inside `#no_bounds_check`.
- **Arenas.** Each tree owns one arena, and the editor resets it on every keystroke. Temporary work uses a thread-local scratch arena with savepoints.
- **Syntax as data.** One small interpreter both parses and prints from the rules. It backtracks, recovers from errors per line, and ranks what it expected so error messages stay short.

## Quick start

```text
./install.ps1                                  # build everything and install the VS Code extension
bin/funC.exe print examples/fib.func lisp      # print in another syntax
bin/funC.exe check examples/fizzbuzz.func      # parse and type-check
bin/funC.exe c89 examples/fib.func fib.c       # compile to C89
```

In VS Code, reload the window and open a `.func` file. A view opens beside it, and **funC: Switch View Syntax…** changes the syntax. Saving a view writes the tree back to the `.func` file, and the other open views refresh.

## Layout

| Path | |
|---|---|
| [lang/](../lang/) | Core: tree, types, syntax loader, parser, printer, checker (with generics), highlighting |
| [syntaxes/](../syntaxes/) | Built-in syntaxes, embedded at compile time |
| [backends/c89/](../backends/c89/) | C89 code generator: types and generated functions, expressions, statements |
| [cli/](../cli/), [lsp/](../lsp/), [editors/vscode/](../editors/vscode/) | Command-line tool, language server, VS Code extension |
| [web/](../web/) | The compiler as WebAssembly, and `build.ps1` to copy it into a site |

Tests: `odin test lang`, `odin test backends/c89` (builds and runs the output with `zig cc`, `cc`, `gcc` or `clang` when one is installed) and `node lsp/smoke_test.mjs`. The roadmap is in [TODO.md](../TODO.md).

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

## There is no `int`

The integer types have the width their name says: `i8` to `i64`, `u8` to `u64`. An integer literal with nothing around it to say
otherwise is an `i32`, and so are `len` and `cap`. A view may give any type a spelling of its own with `type.NAME = spelling`, so the
Odin, Go, Python, C, Lua and Lisp views write `i32` as `int`, Haskell writes `Int`, and a project that wants Odin's 64-bit `int` says
`type.i64 = int` in its own syntax file. The tree and the canonical `.func` text hold `i32`; error messages follow the view they are
shown in.
