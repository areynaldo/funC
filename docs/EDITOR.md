# The editor

`web/editor/` is a page that edits a funC program as text in any syntax or as a tree you can drag around. It has no
dependencies and no build step: one wasm module (the compiler, as in the playground) and about 2000 lines of plain
JavaScript. `web/build.ps1` copies it next to the playground (`static/func/editor/`).

## How it fits together

The text in the current syntax and the tree are one thing seen twice.

- A **text edit** parses the new text. Uids (identity.odin) keep a node the same node across the edit.
- An **edit of the tree** (move, delete, insert, duplicate, rename) changes the tree in wasm (`web/editor.odin`), prints it in the
  current syntax and parses that again, so the positions the page highlights with are always those of the text on screen.
  If the print does not read back, the document is put back as it was.
- The page never holds a second copy of the tree. After a change it reads the tables the module wrote (`doc_snapshot`: a row of
  eleven numbers per node in preorder; `doc_tokens`; the problems) into plain arrays (`core.js`), and every pane draws from those.

| file | what it is |
| --- | --- |
| `core.js` | the document: tables, edits, undo. No DOM, so `check_editor.js` runs it in node |
| `code.js`, `vim.js` | the text pane (a textarea over a highlighted copy) and the vim engine (`check_vim.js`) |
| `structure.js` | the outline and the blocks, drag and drop, keys |
| `views.js` | how nodes look, and the registry of custom views |
| `map.js` | the treemap: area is the size of the tree below a node, colour its kind |
| `diagram.js` | boxes and arrows: a box per node with a row per field, an arrow from each row to its child. Editable: drag a box onto a row or beside another box, `+` adds, double-click renames. Shares the drag controller of `structure.js` through a provider |
| `app.js` | wiring: selection, toolbar, palette, prompt, command line |

## Holes

A value that is still to be written is the name `_hole` (every syntax reads it as a name; a bare `_` is not one in lisp and
gdscript). Deleting a value from a place that needs one leaves a hole, the checker reports it, and the tree shows it as `?`.
Double click it, or press enter on it, to type an expression (read in the syntax you are using) or pick a node.

## A custom view

A view says which nodes it takes and gives their HTML. What it shows is still the tree, so a click, a drag or a typed value is
an edit like any other.

```js
FuncViews.register({
	name: "swatch",
	match(doc, row) { return doc.kindName(row) === "literal" && doc.atom(doc.children[row][0]) === "Color"; },
	render(doc, row, ctx) { return `<span class="n" data-uid="${doc.uid(row)}" data-view="swatch">…${ctx.plain(row)}</span>`; },
	handle(type, event, element, ctx) { /* ctx.apply(() => ctx.doc.setAtom(uid, "255")); return true when it took the gesture */ },
});
```

`ctx.child(row)` is the usual look of any node, so a view can nest the others (a table's cells are nodes). The built-in views
(`views.js`) are a table for an array of records, a colour picker for `Color{r, g, b}`, a number that scrubs when dragged, and a
switch for `true` and `false`.

## Checks

```
odin build web -target:js_wasm32 -out:func.wasm
node web/editor/check_editor.js <folder with func.wasm>     the document through wasm: edits, views, undo, positions
node web/editor/check_vim.js                                the vim engine on a plain string
node web/check_views.js <folder>                            every pair of syntaxes (unchanged)
```

## What it costs

Measured in Edge, on a program of 150 procedures (1955 lines, 5700 nodes): parse, uids, check and tables in wasm 13 ms; a
keystroke through every pane about 40 to 60 ms; at 5200 lines (15000 nodes) about 140 ms. The wasm side is not the limit, the
DOM is: each top-level declaration keeps its element while its text, problems and folds are the same, the text pane touches only
the lines whose html changed, and off-screen declarations use `content-visibility: auto`.
