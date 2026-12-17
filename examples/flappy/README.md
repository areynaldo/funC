# Flappy bird

A small game in funC, using raylib through `import "vendor:raylib"`.

```text
cd examples/flappy
funC run flappy.func
```

Space or a click flaps. Fly through the gaps. Space restarts after a crash.

## Setup

- **raylib.** On Windows: `scoop bucket add extras`, then `scoop install raylib-mingw`. Elsewhere, set `RAYLIB` to a folder with `include/` and `lib/libraylib.a`.
- **A C compiler.** funC uses `zig cc`, then gcc, clang or tcc, whichever it finds. Or set `cc` in `func.project`.
- **tcc**, for the `#meta` procedure: `scoop install tcc`.
- **`func.project`** says where the headers and libraries are. `shim.c` and the Windows `-l` flags in it are only needed for the mingw build of raylib.

## What to look at

- `flappy.func` is the tree form, the one source of the program. Print it in any view with `funC print flappy.func odin` (or `rust`, `gdscript`, ...). The C that comes out is the same.
- `../../vendor/raylib.fodin` is the binding. It declares the part of raylib the game uses. `#foreign` says where each declaration lives. Nothing is generated.
- **`#macro`** (`die_if`, `hits`): a macro is a procedure whose call is replaced by its body. A macro sees the names of its own file (`die`, `BIRD_RADIUS`), and what it declares can't clash with the caller's. A backtick reaches the caller's scope: `` `game `` in `die_if` is the caller's `game`, and its `return` returns from the caller. `hits(top)` uses the caller's `` `bird ``.
- **`#meta`** (`cloud_layout`): runs when the program is built and prints declarations. It works out where the clouds go and writes `cloud_x`, `cloud_y` and `cloud_size` as ordinary procedures. `funC expand flappy.func` shows them, each tagged `#generated("cloud_layout")`. It runs native code with tcc, so `func.project` has to say `meta = on` (tcc is found on `PATH` or in scoop).
