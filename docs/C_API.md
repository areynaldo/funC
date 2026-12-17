# The funC C API (design)

[include/funC.h](../include/funC.h) is the header. Nothing in it is built yet: this is the contract the implementation
will be written to, so the examples below compile against it as it stands.

The goal is that someone can write an editor plug-in, a graph of a program, a linter or a code explorer in an afternoon, in
C, C++, Zig, Rust (through bindgen), Python (ctypes) or anything with a C FFI. funC is written in Odin, but the library is
a plain C ABI: `libfunC.a`, `funC.dll`, `libfunC.so`, plus the wasm module for the browser.

## What it follows from other APIs

| API | What it taught |
|---|---|
| SQLite | A tiny surface, opaque handles, a status code for everything, strings that live as long as the handle that gave them. |
| tree-sitter | Nodes as small copyable values, a cursor to walk without allocating, byte spans on every node. |
| Lua | One context object, no globals, a stack-free API where a value is a value. |
| libclang | Reflection tables for node kinds, and diagnostics as data with spans and fix text. |
| Vulkan / WebGPU | A `size` first in every struct you fill, so a new field is not a new ABI. |
| stb | One header, no build system needed for the common use. |

## Shape

Three handles, and values for everything else.

- `fc_context`: the syntaxes. Create it once, load your own `.syntax` files into it, then share it between threads read-only.
- `fc_tree`: one program. Nodes live inside it. It owns its text, comments and diagnostics.
- `fc_render`: the tree written in one view, with where every node ended up. It is what an editor draws and what a
  visualization lines its shapes up with.

Text is `fc_str` everywhere: pointer and length, UTF-8, no NUL needed. A string the library gives you lives as long as the
handle it came from; a string you give it is copied if it is kept. There is no function that returns memory you must free.

Every function that can fail returns `fc_status` and writes its result to an out parameter. A parse error is not a failure to
get a tree: broken lines become `unparsed` nodes, so an editor always has something to show, and the diagnostics say why.

## Nodes, kinds and fields

A node is `{tree, id}`: copy it, compare it, keep it in an array. It is valid until the tree is edited. What survives an edit is
the `fc_uid`, which stays the same for a node that was kept, across re-parses of the text too (this is `assign_uids`
in `lang/identity.odin`). Hold uids in your UI state and look the node up again with `fc_node_find_uid`.

Kinds are data, not an enum you have to mirror. `fc_kind_at` lists every kind with its fields (child, list or atom, optional
or not), so a generic tool (a tree view, a diff, a graph) needs no kind-specific code, and a tool that wants only calls can
find the kind by name: `fc_kind_find(FC_STR("call"), &kind)`.

## Views and rendering

`fc_render_create(tree, "python", &render)` writes the tree in a view. From the render you get:

- the text, the lines, and offset to line and column (`fc_utf16_column` for editors that count UTF-16);
- node to range (`fc_render_node_span`) and cursor to node (`fc_render_node_at`): what a click or a cursor means;
- the runs: the pieces of text in order, each with its node and a role (keyword, name, number, ...). That is syntax
  highlighting with no grammar, in every syntax, and it is also the hit-test table for a custom-drawn editor.

These are the same `Render { text, runs, by_node, lines }` that `lang/runs.odin` builds today.

## Edits

Text editing is for people. Tools edit by node: `fc_tree_apply` takes a batch of ops, `replace`, `insert_before`, `insert_after`,
`remove`, `rename`, `set_comment`, `set_atom`, each naming its node by uid, and applies all of them or none. After a batch
`fc_tree_change_at` says which uids were added, removed or changed, so an editor redraws only that. `fc_tree_undo` goes one batch
back. The text of a view is derived from the tree, so a rename is one write, and no text is patched.

## Decorations, for visualizations

A visualization is a pass: a function that gets the tree and a render and adds decorations (a span, a node, a kind, a text, a color).
The host draws them however it likes: underlines in a terminal, inlay hints and code lenses over LSP, rectangles in a custom
editor. Passes registered in the context run in order and only append, which keeps them composable (the plug-in contract in
the TODO, section 9).

## Examples

### A tool: list every call, with where it is

```c
#include "funC.h"
#include <stdio.h>

static int visit(void *user, fc_node node, uint32_t depth) {
	fc_kind call = *(fc_kind *)user;
	if (fc_node_kind(node) == call) {
		fc_node callee = fc_node_child(node, FC_STR("function"));
		fc_str name = fc_node_atom(callee);
		fc_span where = fc_node_span(node);
		printf("%.*s at byte %u\n", (int)name.length, name.data, where.start);
	}
	return 0;
}

int main(void) {
	fc_context *context; fc_context_create(NULL, &context);
	fc_tree *tree;
	fc_str text = FC_STR("package main\nmain :: proc() {\n    hello()\n}\n");
	fc_tree_parse(context, FC_STR("odin"), text, &tree);
	fc_kind call; fc_kind_find(FC_STR("call"), &call);
	fc_walk(fc_tree_root(tree), visit, &call);
	fc_tree_destroy(tree); fc_context_destroy(context);
}
```

### A visualization: the program as a Graphviz graph, with no kind-specific code

```c
static int emit(void *user, fc_node node, uint32_t depth) {
	fc_kind_info info = { sizeof info };
	fc_kind_at(fc_node_kind(node), &info);
	fc_str atom = fc_node_atom(node);
	printf("n%u [label=\"%.*s %.*s\"];\n", fc_node_uid(node), (int)info.name.length, info.name.data, (int)atom.length, atom.data);
	if (fc_node_parent(node).id) printf("n%u -> n%u;\n", fc_node_uid(fc_node_parent(node)), fc_node_uid(node));
	return 0;
}
/* fc_walk(fc_tree_root(tree), emit, NULL); */
```

### An editor: click to select, highlight by role

```c
fc_render *render; fc_render_create(tree, FC_STR("python"), &render);
for (size_t i = 0; i < fc_render_run_count(render); i += 1) {
	fc_run run = fc_render_run_at(render, i);
	draw_text(fc_render_text(render), run.span, color_of(run.role));
}
fc_node under_mouse = fc_render_node_at(render, offset_of_click);
selected = fc_node_uid(under_mouse);          /* keep the uid, not the node */
```

### A refactoring: rename a procedure

```c
fc_op op = { FC_OP_RENAME, uid_of_the_procedure, {0}, FC_STR("render_frame") };
if (fc_tree_apply(tree, &op, 1) != FC_OK) { /* the diagnostics say why: a name is taken, a node is gone */ }
```

## Building it

The library is a thin layer over what is already in `lang/`: `parse`, `render_tree`, `assign_uids`, `check`, `c89.generate`.
The Odin side exports with `@(export)` and `"c"` calling convention, as `web/web.odin` already does for the browser, and
`odin build -build-mode:static` or `:dll` makes the library. The header is hand-written (it is the contract), and a test
checks it against the exports.

Order of work, each step usable on its own:

1. Context, trees, parse, diagnostics, render (text, lines, spans, runs): enough for a read-only viewer or a linter.
2. Nodes, cursor, reflection tables: enough for any analysis or graph.
3. Uids and `fc_tree_reparse`: enough for an editor that keeps its state across edits.
4. Ops, undo and the change list: this needs the operation buffer from TODO section 10.
5. Passes and decorations: the plug-in contract from TODO section 9.
6. Compile to C89, and a wasm build with the same functions.

## Tests

- The header compiles as C89, C99, C11 and C++17 with `-Wall -Wextra -Werror` (checked now, with zig cc). Only the helper macros `FC_STR` and `FC_NO_NODE` need C99 compound literals; C89 code fills the two fields by hand.
- `sizeof` and `offsetof` checks on every struct, so an ABI change is a test failure.
- The examples above are built and run in CI and compared with the CLI's output.
- Fuzz the API with the existing fuzzers: random op batches against a tree, and a tree after each batch must print and parse back the same.
- A leak check on every handle pair (`create`/`destroy`), run under the test allocator.

## Open questions

- Whether `fc_node` should carry the uid as well, so a node is its own stable reference (16 bytes instead of 8). It would make
  `fc_node_find_uid` unnecessary, and cost a lookup per node when making one.
- Whether the context should be mutable after trees exist (loading a syntax while editors are open), with a version number
  that tells a render it is stale. The language server does this today by reloading.
- Whether the C API should expose the macro and `#meta` expansion as a step (`fc_tree_expand`), or keep it inside compile.
