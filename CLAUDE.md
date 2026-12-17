# funC: notes for agents

funC is a language whose programs are stored as a tree. Syntaxes ("views") are `.syntax` files; the compiler is
written in Odin, with a C89 backend, a language server, a VS Code extension and a wasm build.

**Read [docs/STYLE.md](docs/STYLE.md) before writing code.** In short: plain data, flat procedures, full names on every
variable, small steps, no ceremony. Model: rxi's code, Handmade, data-oriented design.

## Rules that are easy to break

- The tree is the source of truth. Do not make Odin or any one view canonical, and do not self-host the compiler.
- Always keep the rust, lua, python, go and odin views working. Check with `node web/check_views.js <folder>`.
- Macros live in the same language. No separate macro syntax and no string codegen.
- There is no built-in `int`. A view may spell `i32` as `int`.
- Generated C must pass `-std=c89 -pedantic -Wall -Wextra -Werror`.
- Measure before and after a speed change (`funC profile`); put the number in the commit.
- `git add` only the files you changed. Never commit the user's own untracked files.
- Run `.ps1` scripts (`web/build.ps1`, `install.ps1`) through PowerShell, not bash.
- Never put the user's email or personal details in a request to an outside service.

## Checks before a commit

```
odin test lang
odin test backends/c89
odin test meta
odin test build
odin test lsp
```

Long fuzz: `-define:ODIN_TEST_NAMES=lang.fuzz_every_syntax,lang.fuzz_noise -define:FUZZ_ITERATIONS=300 -define:FUZZ_SEED=n`.
