# The editor

`web/editor/` is a small playground: the program is written as **text**, in any syntax, on the left; on the right is the same tree
shown some way. The text is the only place you type. The page has no build step: one wasm module (the compiler, as in the
playground), about 2000 lines of plain JavaScript, and two small libraries for the diagram (dagre for the layout, panzoom for
pan and zoom). `web/build.ps1` copies it next to the playground (`static/func/editor/`).

## What the right side can show

| Show | what it is |
| --- | --- |
| Outline | the tree, a node a line, folding; click selects (the text jumps to it); drag a node to move it, which is an edit of the tree written back into the text |
| Diagram | boxes and arrows at two levels of abstraction (below) |
| Map | a treemap: area is the size of the tree below a node, colour its kind, red has problems |
| C89, Canonical tree | what the program compiles to, or the tree as a `.func` file |
| Macros expanded, Loops unrolled | the same program with `#macro` calls replaced by their bodies, and `for i in 0..<3` with literal bounds written out (`lang/transforms.odin`) |
| Calls as methods, Calls as pipes | the same program in the `method` and `pipe` views |

The transformations are displays: nothing is written back, and the program is not changed.

### The diagram

- **Overview** is a UML class diagram of the declarations, at three degrees of detail: *names* (a box and its arrows), *signatures*
  (fields, or parameters and result) and *statements* (a procedure's statements written inside its box, blocks nested). Zoom in and the
  detail follows (**auto**), or pick one. A solid arrow goes from a struct to the type a field holds, a dashed one from a procedure to
  the types it takes and the procedures it calls; **calls**, **types** and **notes** (comments) can be switched off. Metadata shows as
  a stereotype (`«fn, macro»`, `«const, view: table»`). Comments are read from the text, so they show in every syntax.
- **AST** is the tree of one declaration or statement, a box for each node, opened to a readable depth (click ▸ to open more).
  Double click any box to open it there.

Wheel and drag move around; the buttons zoom and fit.

## Metadata and custom views

`#view("table", "Waypoints")` in front of a declaration is metadata, a directive like `#test` or `#foreign`: every syntax prints
it, the checker only checks that its arguments are strings, and the C backend ignores it. The editor reads it to choose a view for
that declaration. The outline shows a declaration that holds an array of records as a table, a row for each record and a column
for each field, with the caption and the directive itself on its header. The choice travels with the program.

A view is a plain object that says which nodes it takes and gives their HTML (`views.js`):

```js
FuncViews.register({
	name: "table",
	match(doc, row) { /* a directive named view, with "table" first */ },
	render(doc, row, ctx) { return `<div class="n card" data-uid="${doc.uid(row)}">…</div>`; },
});
```

Views only show. To add one, register it and use `#view("yourname")` on a declaration.

## How it fits together

The text in the current syntax and the tree are one thing seen twice.

- A **text edit** parses the new text. Uids (identity.odin) keep a node the same node across the edit.
- A **drag in the outline** changes the tree in wasm (`web/editor.odin`), prints it in the current syntax and parses that again, so
  the positions the page highlights with are always those of the text on screen. If the print does not read back, the document is
  put back as it was.
- The page never holds a second copy of the tree. After a change it reads the tables the module wrote (`doc_snapshot`: a row of
  eleven numbers per node in preorder; `doc_tokens`; the problems) into plain arrays (`core.js`), and every pane draws from those.

| file | what it is |
| --- | --- |
| `core.js` | the document: tables, edits, undo. No DOM, so `check_editor.js` runs it in node |
| `code.js`, `vim.js` | the text pane (a textarea over a highlighted copy) and the vim engine (`check_vim.js`) |
| `structure.js` | the outline: fold, select, drag and drop, keys |
| `diagram.js` | the two levels of the diagram; `dagre.min.js` and `panzoom.min.js` are the libraries it uses |
| `views.js` | how kinds are named and coloured, and the custom views |
| `map.js` | the treemap |
| `app.js` | wiring: selection, the Show menu, toolbar, command line, examples and links |

## Holes

A value that is still to be written is the name `_hole` (every syntax reads it as a name; a bare `_` is not one in lisp and gdscript).
Moving a value out of a place that needs one leaves a hole, the checker reports it, and the outline shows it as `?`.

## Checks

```
odin build web -target:js_wasm32 -out:func.wasm
node web/editor/check_editor.js <folder with func.wasm>     the document through wasm: edits, undo, positions
node web/editor/check_vim.js                                the vim engine on a plain string
node web/check_views.js <folder>                            every pair of syntaxes, with the examples
```
