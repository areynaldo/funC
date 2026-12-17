# Flappy bird

A small game in funC, using raylib through `import "vendor:raylib"`.

```text
cd examples/flappy
funC run flappy.fodin
```

Space or a click flaps. Fly through the gaps. Space restarts after a crash.

## Setup

- **raylib.** On Windows: `scoop bucket add extras`, then `scoop install raylib-mingw`. Elsewhere, set `RAYLIB` to a folder with `include/` and `lib/libraylib.a`.
- **A C compiler.** funC uses `zig cc`, then gcc, clang or tcc, whichever it finds. Or set `cc` in `func.project`.
- **`func.project`** says where the headers and libraries are. `shim.c` and the Windows `-l` flags in it are only needed for the mingw build of raylib.

## What to look at

- `flappy.fodin` is written in the Odin view. Print it in another view with `funC print flappy.fodin rust`. The C that comes out is the same.
- `../../vendor/raylib.fodin` is the binding. It declares the part of raylib the game uses. `#foreign` says where each declaration lives. Nothing is generated.
