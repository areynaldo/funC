# funC

**One program. Any syntax.**

funC stores a program as a tree, not as text. Read and write it in the syntax you like; the program stays the same.

![Figure 1. A program is a tree. Each syntax is a view that reads and writes it; the compiler works on the tree.](docs/overview.svg)

- **Ten views:** Odin, Rust, Go, Python, GDScript, Lua, C, Haskell, Lisp and the tree form. A view is a short `.syntax` file.
- **Macros in the same language.** A `#macro` is a normal procedure. A `#meta` procedure writes declarations at build time.
- **Compiles to C89** (`-std=c89 -pedantic -Werror`). Calls C libraries: `import "vendor:raylib"`.
- **Clear errors**, the same words in every view. Language server and VS Code extension.

## Try it

The [playground](https://areynaldo.com/func/editor/) runs in the browser. From a checkout (build with `odin build cli -out:bin/funC.exe`):

```text
funC check examples/fib.func              check a program
funC print examples/fib.func rust         show it in another view
funC c89 examples/fib.func out.c          compile it to C
```

## VS Code

A language server ([lsp/](lsp/)) and a VS Code extension ([editors/vscode/](editors/vscode/)). Open a `.func` file and a view opens beside it; **funC: Switch View Syntax…** changes the syntax. You get live diagnostics and highlighting for every syntax, including ones you write, and saving a view writes the tree back. Run `./install.ps1` to build and install it.

More: [Reference](docs/REFERENCE.md) · [Design](DESIGN.md) · [Examples](examples/) · [C API](docs/C_API.md) · [Style](docs/STYLE.md)

Tests: `odin test lang`, `backends/c89`, `meta`, `build`, `lsp`; `node web/check_views.js <folder>` checks every pair of views.

## Credits

- [Odin](https://odin-lang.org) (Ginger Bill): the language shape, its checker, and generics, `context` and import aliases.
- [Dion Systems](https://dion.systems) (Ryan Fleury, Allen Webster): a program is a structure, not text.
- [Hazel](https://hazel.org) (Cyrus Omar and the Hazel group): typed holes, *Live Functional Programming with Typed Holes*, POPL 2019.
- Jai (Jonathan Blow), Zig (Andrew Kelley), Nim (Andreas Rumpf): macros in the same language.
- Vim (Bram Moolenaar): the editor keys.
- [dagre](https://github.com/dagrejs/dagre) (Chris Pettitt), [panzoom](https://github.com/anvaka/panzoom) (Andrei Kashcha): the diagram.
