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
