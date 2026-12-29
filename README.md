# funC

**One program. Any syntax.**

*funC is pronounced "fun-C", "fancy" or "funk". Pick one.*

funC stores your program as a tree, not as text. You read and write it in the syntax you like. Someone else uses a different one. The program stays the same.

```text
Odin view                                  Python view

fib :: proc(n: int) -> int {               def fib(n: int) -> int:
    if n < 2 {                                 if n < 2:
        return n                                   return n
    }                                          return fib(n - 1) + fib(n - 2)
    return fib(n - 1) + fib(n - 2)
}
```

Edit one view. The other views change with it. Nothing is lost.

## Where it comes from

funC borrows from a few places, and says so:

- **[Odin](https://odin-lang.org).** The language's shape: plain data, explicit allocators, `proc`, `struct`, `union`, `bit_set`, `distinct`, `#soa`, `defer`, and bindings written as packages (`vendor:`) instead of generated blobs. The Odin view is the default one, and the compiler itself is written in Odin.
- **[Jai](https://github.com/BSVino/JaiPrimer/blob/master/JaiPrimer.md).** Metaprogramming in the same language: hygienic macros, `#run`-style compile-time work and `#meta` procedures that add declarations, with no second macro language and no string templates.
- **Dion** (Dion Systems: Ryan Fleury and Allen Webster, "Mr. 4th Dimention"). The idea that a program is a structure and not text: the tree is the source of truth, and the editor shows whichever notation you like. funC's `.syntax` files, stable node identity and annotations on the tree follow from that.

- **Odin's checker, specifically.** Generic structs, the implicit `context` allocator, import aliases and the way a parametric type is instantiated and cached were worked out by reading Odin's own `check_type.cpp` and its parapoly design, then rewritten for funC's tree.
- **[Hazel](https://hazel.org).** The editor demo's holes: deleting a node leaves a typed hole instead of an invalid program, so the tree stays well formed while you edit it. The rest of the structure-editor idea (dragging blocks, no text in between) comes from there too.
- **Zig, Nim and Jai** for macros that are ordinary code in the same language, not a second macro syntax.
- **[rxi](https://github.com/rxi), Handmade and data-oriented design** for how the code is written: plain data, flat procedures and small steps (see `docs/STYLE.md`).
- **Vim** for the editor's keys.

Everything else in the repository is our own take on those ideas. If you know any of them, the names and the habits should feel familiar.

## Why use it

- **Pick your syntax.** Ten views are built in: Odin, Rust, Go, Python, GDScript, Lua, C, Haskell, Lisp and the tree form. A view is a short `.syntax` file. Write your own.
- **Clear errors.** Each error shows the line, marks the mistake, and suggests a fix. The words are the same in every view.
- **Macros in the same language.** A `#macro` is a normal procedure. No second language to learn. Variables inside a macro never clash with yours.
- **Build-time programs.** A `#meta` procedure runs at build time and writes declarations. Generated code carries a `#generated` tag. It stays visible.
- **Calls C libraries.** Bindings are funC files, as in Odin. `import "vendor:raylib"` works today. A flappy bird demo is in [examples/flappy](examples/flappy).
- **Compiles to C89.** The output builds with `-std=c89 -pedantic -Werror`. Use any C compiler.
- **Editor support.** A language server and a VS Code extension. Add a `func.project` file to choose your views.

## Try it

No install: the [playground](https://areynaldo.com/func/) runs funC in your browser. Or from a checkout:

```text
funC check examples/fib.func              check a program
funC print examples/fib.func rust         show it in another view
funC c89 examples/fib.func out.c          compile it to C
funC run examples/flappy/flappy.func      build and run (needs raylib)
funC expand app.fodin                     show macros and generated code
```

Build it with [Odin](https://odin-lang.org/): `odin build cli -out:bin/funC.exe`.

## Learn more

- [Reference](docs/REFERENCE.md): the language, the views and the tools.
- [Playground](https://areynaldo.com/func/): one program in any syntax, or as C89, in the browser.
- [Design](DESIGN.md): how macros and extensions work.
- [Examples](examples/): programs, a macro example and a project file.

## Testing

```
odin test lang                      # the language, every syntax, and a short fuzz
odin test backends/c89              # the C89 backend (builds and runs the C when a C compiler is there)
odin test meta && odin test build && odin test lsp
node web/check_views.js <folder>    # every pair of views through the browser module
funC profile examples/showcase.func # where the time goes (build with -define:PROFILE=true for the parser's zones)
```

The fuzzers take `-define:FUZZ_SEED=n -define:FUZZ_ITERATIONS=n`: `lang.fuzz_every_syntax`, `lang.fuzz_noise`, `lang.fuzz_syntax_files` and `c89.fuzz_pipeline` (every damaged program that checks must come out as strict C89). A failure prints its seed and keeps the input. CI runs a long fuzz every week, and `release.ps1` builds a release into `dist/`.

## C API

A design for a C library to write editors, visualizations and tools on top of funC: [docs/C_API.md](docs/C_API.md), with the header in [include/funC.h](include/funC.h). Not built yet.

How code here is written: [docs/STYLE.md](docs/STYLE.md).
