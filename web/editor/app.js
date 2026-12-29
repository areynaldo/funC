// The page: loads the module, owns the one document and what is selected, and connects the panes to it.
// Every pane asks the app to change things (`apply`, `textChanged`, `select`) and the app redraws them all, so no pane knows of another.
(async function () {
	const $ = (id) => document.getElementById(id);
	const escapeHtml = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

	const SEED = `package main

import "core:fmt"

Point :: struct {
	x: int,
	y: int,
}

Color :: struct {
	r: int,
	g: int,
	b: int,
}

LIMIT :: 100

distance2 :: proc(a: Point, b: Point) -> int {
	dx := a.x - b.x
	dy := a.y - b.y
	return dx * dx + dy * dy
}

fizz :: proc(n: int) {
	for i in 1 ..< n {
		if i % 15 == 0 {
			fmt.println("fizzbuzz")
		} else if i % 3 == 0 {
			fmt.println("fizz")
		} else {
			fmt.println(i)
		}
	}
}

main :: proc() {
	points := []Point{Point{x = 1, y = 2}, Point{x = 4, y = 6}, Point{x = 9, y = 1}}
	sky := Color{r = 90, g = 160, b = 255}
	enabled := true
	total := 0
	for p in points {
		total += distance2(p, Point{x = 0, y = 0})
	}
	if enabled && total < LIMIT {
		fmt.println(total)
	}
	fmt.println(sky.r)
	fizz(16)
}
`;

	// what the palette offers: kinds by name, in groups
	const PALETTE = [
		["declarations", ["proc", "struct", "enum", "union", "const"]],
		["statements", ["if", "for_range", "for_each", "while", "return", "var", "assign", "expr", "switch", "break"]],
		["values", ["id", "int", "float", "str", "call", "select", "index", "literal"]],
		["operators", ["add", "sub", "mul", "eq", "lt", "and", "not"]],
		["types", ["type", "pointer", "slice", "array"]],
	];

	const status = $("status");
	const doc = await FuncDoc.load("../func.wasm");
	const language = doc.language;
	const app = { doc, selUid: -1, focused: "tree", layout: "split", vim: false };
	let toastTimer = 0;
	let saveTimer = 0;

	// ---- the things the panes call ----

	app.selectedRow = () => (app.selUid < 0 ? -1 : doc.rowOfUid(app.selUid));

	app.focus = (which) => { app.focused = which; };

	app.say = (text) => { $("message").textContent = text || ""; if (text) toast(text); };

	function toast(text) {
		const box = $("toast");
		box.textContent = text;
		box.hidden = false;
		clearTimeout(toastTimer);
		toastTimer = setTimeout(() => { box.hidden = true; }, 2200);
	}

	// select a node by uid; `from` is the pane it was selected in, which already shows it
	app.select = (uid, from) => {
		app.selUid = uid;
		const row = app.selectedRow();
		structure.mark();
		diagram.onSelect(row);
		code.render();
		map.render();
		renderInspector();
		if (row < 0) return;
		if (from !== "tree") structure.reveal(row);
		if (from !== "code") code.reveal(row, from === "map" && app.layout === "code");
	};

	// the caret is in a node of the text: that node is the selection
	app.selectFromCaret = () => {
		if (code.text !== doc.text || doc.n === 0) return;
		let at = doc.byteOfIndex(code.input.selectionStart);
		const text = doc.text, index = code.input.selectionStart;
		if (index > 0 && /\w/.test(text[index - 1]) && !/\w/.test(text[index] || " ")) at = doc.byteOfIndex(index - 1);
		const row = doc.nodeAt(at);
		if (row >= 0 && doc.uid(row) !== app.selUid) app.select(doc.uid(row), "code");
	};

	// the person typed in the text: read it, and show the other panes what it says
	app.textChanged = (text, group) => {
		const result = doc.open(text, doc.view, group);
		if (result < 0) status.textContent = "can't read this";
		redraw(false);
		persist();
	};

	// an edit of the tree. `coalesce` makes a run of them (dragging a number) one undo step
	// `selectAfter`: a function that says what to select once it is done (the node that took the place of a deleted one)
	app.apply = (run, coalesce, selectAfter) => {
		const code_ = coalesce ? doc.coalesce(coalesce, run) : run();
		if (code_ !== 0) toast(doc.syntaxErrors > 0 ? "fix the syntax error first" : doc.note(code_) || "that did not work");
		redraw(true);
		persist();
		if (code_ === 0 && selectAfter) app.select(selectAfter(), "tree");
		else if (app.selUid >= 0 && app.selectedRow() < 0) app.select(-1, "tree");
		return code_ === 0;
	};

	app.undo = () => { if (doc.undo()) { redraw(true); persist(); } else toast("nothing to undo"); };
	app.redo = () => { if (doc.redo()) { redraw(true); persist(); } else toast("nothing to redo"); };

	// ---- drawing the panes ----

	// the output pane: the same program as the canonical tree or as the C89 it compiles to (only worked out while it is shown)
	function renderOutput() {
		if (app.layout !== "output") return;
		const started = performance.now();
		const result = language.convert(doc.text, doc.view, $("output-kind").value);
		$("output-text").textContent = result.text || "";
		$("output-problems").innerHTML = result.problems.map((line) => `<div class="bad">${escapeHtml(line)}</div>`).join("");
		$("output-note").textContent = `${(performance.now() - started).toFixed(1)} ms`;
	}
	$("output-kind").addEventListener("change", renderOutput);

	function redraw(textChanged) {
		code.sync();
		structure.render();
		diagram.render();
		renderOutput();
		map.render();
		renderInspector();
		renderProblems();
		const errors = doc.problems.filter((problem) => problem.severity < 2).length;
		const warnings = doc.problems.length - errors;
		status.className = "status" + (errors ? " bad" : "");
		status.textContent = doc.syntaxErrors ? `${doc.syntaxErrors} syntax error${doc.syntaxErrors > 1 ? "s" : ""}` : errors ? `${errors} problem${errors > 1 ? "s" : ""}` : warnings ? `ok · ${warnings} warning${warnings > 1 ? "s" : ""}` : "ok";
		$("undo").disabled = doc.undoStack.length === 0;
		$("redo").disabled = doc.redoStack.length === 0;
	}

	function renderInspector() {
		const box = $("inspector");
		const row = app.selectedRow();
		if (row < 0) { box.innerHTML = `<div class="cap">node</div><div class="dim">Click a node in the tree, the map or the text.</div>`; return; }
		const crumbs = [];
		for (let at = row; at >= 0; at = doc.parent(at)) crumbs.unshift(`<a data-uid="${doc.uid(at)}">${escapeHtml(FuncViews.label(doc.kindName(at)))}${doc.atom(at) && at !== row && doc.atom(at).length < 14 ? " " + escapeHtml(doc.atom(at)) : ""}</a>`);
		const field = doc.fieldOf(row);
		const type = doc.syntaxErrors === 0 ? doc.typeOf(row) : "";
		const rows = [["kind", doc.kindName(row)], ["in", field ? field.name : "—"]];
		if (doc.atom(row)) rows.push(["text", `<code>${escapeHtml(doc.atom(row))}</code>`]);
		if (type) rows.push(["type", `<code>${escapeHtml(type)}</code>`]);
		rows.push(["size", doc.last[row] - row + 1 + " nodes"]);
		box.innerHTML = `<div class="cap">node</div><div class="crumbs">${crumbs.join(" › ")}</div><div class="kv">${rows.map(([key, value]) => `<span>${key}</span><span>${value}</span>`).join("")}</div>`;
	}

	function renderProblems() {
		const box = $("problems");
		if (!doc.problems.length) { box.innerHTML = `<div class="cap">problems</div><div class="dim">none</div>`; return; }
		box.innerHTML = `<div class="cap">problems</div>` + doc.problems.map((problem, index) => {
			const before = doc.text.slice(0, doc.indexOfByte(problem.start));
			const line = before.split("\n").length;
			return `<div class="problem ${problem.severity === 2 ? "w" : "e"}" data-problem="${index}"><b>${line}</b> ${escapeHtml(problem.message)}</div>`;
		}).join("");
	}

	function persist() {
		clearTimeout(saveTimer);
		saveTimer = setTimeout(() => {
			try { localStorage.setItem("funC.editor", JSON.stringify({ text: doc.text, view: doc.view })); } catch (error) { /* private mode: nothing to keep */ }
		}, 300);
	}

	// ---- panes ----

	const code = new CodePane($("code"), app);
	const structure = new Structure($("structure"), app);
	const diagram = new Diagram($("diagram"), app, structure);
	const map = new MapView($("map"), app);

	// ---- the toolbar ----

	const views = language.syntaxes();
	$("view").innerHTML = views.map((view) => `<option value="${escapeHtml(view.name)}">${escapeHtml(view.title)}</option>`).join("");
	$("view").addEventListener("change", (event) => {
		const code_ = doc.setView(event.target.value);
		if (code_ !== 0) toast(doc.syntaxErrors ? "fix the syntax error first" : "this tree can't be written in that syntax");
		$("view").value = doc.view;
		redraw(true);
		persist();
	});

	function setLayout(layout) {
		app.layout = layout;
		$("main").className = "layout-" + layout;
		for (const button of $("layout").children) button.classList.toggle("on", button.dataset.layout === layout);
		diagram.show(layout === "diagram");
		renderOutput();
		map.render();
	}
	function setStyle(style) {
		structure.mode = style;
		for (const button of $("style").children) button.classList.toggle("on", button.dataset.style === style);
		structure.render();
	}
	$("layout").addEventListener("click", (event) => { const layout = event.target.dataset.layout; if (layout) setLayout(layout); });
	$("style").addEventListener("click", (event) => { const style = event.target.dataset.style; if (style) setStyle(style); });
	$("vim").addEventListener("click", () => setVim(!app.vim));
	$("undo").addEventListener("click", () => app.undo());
	$("redo").addEventListener("click", () => app.redo());
	$("help").addEventListener("click", () => $("helpbox").showModal());

	function setVim(on) {
		app.vim = on;
		$("vim").classList.toggle("on", on);
		code.setVim(on);
		$("cmdline").style.visibility = on ? "visible" : "hidden";
		if (on) code.focus();
	}
	app.vimMode = (name) => { $("mode").textContent = name === "" ? "" : name === "line" ? "V-LINE" : name.toUpperCase(); };
	app.vimPending = (keys) => { $("pending").textContent = keys; };

	// `:` and `/` in the bottom line
	app.commandLine = (prefix, done) => {
		const line = $("cmdline"), input = $("cmd");
		line.classList.add("typing");
		input.value = "";
		input.placeholder = prefix;
		input.focus();
		const finish = (accept) => {
			input.removeEventListener("keydown", onKey);
			input.removeEventListener("blur", onBlur);
			line.classList.remove("typing");
			code.focus();
			if (accept) done(input.value);
		};
		const onKey = (event) => {
			event.stopPropagation();
			if (event.key === "Enter") finish(true);
			else if (event.key === "Escape") finish(false);
		};
		const onBlur = () => finish(false);
		input.addEventListener("keydown", onKey);
		input.addEventListener("blur", onBlur);
	};

	app.exCommand = (command) => {
		const [name, ...rest] = command.trim().split(/\s+/);
		const argument = rest.join(" ");
		const viewNames = views.map((view) => view.name);
		if (["view", "syntax", "v"].includes(name) && argument) return switchView(argument);
		if (name === "set" && argument.startsWith("syntax=")) return switchView(argument.slice(7));
		if (viewNames.includes(name)) return switchView(name);
		if (["text", "code"].includes(name)) return setLayout("code");
		if (name === "split") return setLayout("split");
		if (["diagram", "graph"].includes(name)) return setLayout("diagram");
		if (["output", "c", "c89"].includes(name)) return setLayout("output");
		if (["tree", "outline"].includes(name)) { setLayout("tree"); return setStyle("tree"); }
		if (name === "blocks") { setLayout("tree"); return setStyle("blocks"); }
		if (["w", "write", "wq", "x"].includes(name)) return app.say("saved in this browser");
		if (name === "novim" || command === "set novim") return setVim(false);
		if (name === "help" || name === "h") return $("helpbox").showModal();
		app.say("not a command: " + command);
	};

	function switchView(name) {
		if (!views.some((view) => view.name === name)) return app.say("no syntax named " + name);
		$("view").value = name;
		$("view").dispatchEvent(new Event("change"));
	}

	// ---- the palette: new nodes to drag in ----

	function kindIndex(name) { return doc.schema.byName[name]; }

	function buildPalette() {
		$("palette").innerHTML = PALETTE.map(([title, names]) => `<h4>${title}</h4>` + names.map((name) => {
			const kind = kindIndex(name);
			return `<div class="chip c-${FuncViews.category(doc, kind)}" data-kind="${kind}" title="${name}: drag into the tree, or click to add after the selection">${escapeHtml(FuncViews.label(name))}</div>`;
		}).join("")).join("");
	}

	$("palette").addEventListener("pointerdown", (event) => {
		const chip = event.target.closest("[data-kind]");
		if (!chip || event.button !== 0) return;
		const kind = Number(chip.dataset.kind);
		const start = { x: event.clientX, y: event.clientY };
		let dragged = false;
		if (app.layout === "code") setLayout("split");
		const move = (next) => {
			if (dragged || Math.hypot(next.clientX - start.x, next.clientY - start.y) < 5) return;
			dragged = true;
			structure.beginDrag({ kind }, chip.textContent, next, app.layout === "diagram" ? diagram : null);
		};
		const up = () => {
			removeEventListener("pointermove", move);
			removeEventListener("pointerup", up);
			if (!dragged) insertKind(kind);
		};
		addEventListener("pointermove", move);
		addEventListener("pointerup", up);
	});

	// a click on a palette chip: after the selection when that takes it, else inside it, else at the end of the file
	function insertKind(kind) {
		const row = app.selectedRow();
		const place = row >= 0 ? slotFor(row, "after", kind) : null;
		const target = place || slotFor(0, "into", kind);
		if (!target) return toast("it does not go there");
		app.apply(() => doc.insert(kind, doc.uid(target.parentRow), target.field, target.index));
	}

	// where something of `kind` could go next to (`after`, `before`) or inside (`into`) a node
	function slotFor(row, where, kind) {
		const takes = (parentRow, field) => doc.schema.allows[doc.kind(parentRow)][field][kind] === 1;
		const fieldsOf = (at) => doc.schema.kinds[doc.kind(at)].fields;
		if (where !== "into") {
			// walk up until a list takes it, so a statement added with an expression selected lands beside the statement
			for (let at = row; at >= 0 && doc.parent(at) >= 0; at = doc.parent(at)) {
				const parent = doc.parent(at), field = doc.field(at);
				if (fieldsOf(parent)[field].kind === 2 && takes(parent, field)) return { parentRow: parent, field, index: doc.item(at) + (where === "after" ? 1 : 0) };
			}
		}
		const queue = [row];
		for (let index = 0; index < queue.length; index++) {
			const at = queue[index];
			const fields = fieldsOf(at);
			for (let field = 0; field < fields.length; field++) {
				if (fields[field].kind !== 2 || !takes(at, field)) continue;
				return { parentRow: at, field, index: doc.children[at].filter((kid) => doc.field(kid) === field).length };
			}
			queue.push(...doc.children[at].filter((kid) => doc.kindName(kid) === "block"));
		}
		return null;
	}

	// ---- the prompt: pick a kind, type an expression, find a node ----

	const prompt = { open: false, items: [], index: 0, build: null };

	function showPrompt(options) {
		const box = $("prompt"), input = $("prompt-input");
		prompt.open = true;
		prompt.build = options.build;
		prompt.index = 0;
		box.hidden = false;
		const shown = (element) => element && element.offsetParent !== null ? element : null;
		const anchor = (options.row >= 0 && (shown(structure.element(doc.uid(options.row))) || shown(document.querySelector(`.dn[data-uid="${doc.uid(options.row)}"]`)))) || (app.layout === "diagram" ? $("diagram") : $("structure"));
		const rect = anchor.getBoundingClientRect();
		box.style.left = Math.min(Math.max(rect.left + 20, 10), innerWidth - 360) + "px";
		box.style.top = Math.min(Math.max(rect.bottom + 4, 40), innerHeight - 340) + "px";
		$("prompt-hint").textContent = options.hint || "";
		input.value = "";
		input.placeholder = options.placeholder || "";
		input.focus();
		fillPrompt();
	}

	function fillPrompt() {
		const query = $("prompt-input").value;
		prompt.items = prompt.build(query);
		prompt.index = Math.min(prompt.index, Math.max(prompt.items.length - 1, 0));
		$("prompt-list").innerHTML = prompt.items.map((item, index) => `<li class="${index === prompt.index ? "on" : ""}" data-index="${index}">${item.html}<small>${escapeHtml(item.small || "")}</small></li>`).join("");
		const on = $("prompt-list").querySelector(".on");
		if (on) on.scrollIntoView({ block: "nearest" });
	}

	function closePrompt() {
		prompt.open = false;
		$("prompt").hidden = true;
		(app.focused === "code" ? code : structure.host).focus({ preventScroll: true });
	}

	function choose(index) {
		const item = prompt.items[index];
		const text = $("prompt-input").value;
		closePrompt();
		if (item) item.run(text);
	}

	$("prompt-input").addEventListener("input", () => { prompt.index = 0; fillPrompt(); });
	$("prompt-input").addEventListener("keydown", (event) => {
		event.stopPropagation();
		if (event.key === "Escape") closePrompt();
		else if (event.key === "Enter") { event.preventDefault(); choose(prompt.index); }
		else if (event.key === "ArrowDown" || (event.ctrlKey && event.key === "n")) { event.preventDefault(); prompt.index = Math.min(prompt.index + 1, prompt.items.length - 1); fillPrompt(); }
		else if (event.key === "ArrowUp" || (event.ctrlKey && event.key === "p")) { event.preventDefault(); prompt.index = Math.max(prompt.index - 1, 0); fillPrompt(); }
	});
	$("prompt-input").addEventListener("blur", () => setTimeout(() => { if (prompt.open && document.activeElement !== $("prompt-input")) closePrompt(); }, 120));
	$("prompt-list").addEventListener("pointerdown", (event) => {
		const item = event.target.closest("li");
		if (item) { event.preventDefault(); choose(Number(item.dataset.index)); }
	});

	// the kinds a place takes, best match for the typed text first
	function kindItems(parentRow, field, query, run) {
		const allows = doc.schema.allows[doc.kind(parentRow)][field];
		const wanted = query.trim().toLowerCase();
		const items = [];
		doc.schema.kinds.forEach((kind, index) => {
			if (!allows[index] || kind.name === "unparsed" || kind.name === "directive" || kind.name === "caller") return;
			const name = FuncViews.label(kind.name);
			const hay = (name + " " + kind.name).toLowerCase();
			const score = !wanted ? 2 : name.toLowerCase().startsWith(wanted) || kind.name.startsWith(wanted) ? 0 : hay.includes(wanted) ? 1 : -1;
			if (score >= 0) items.push({ score, html: `<span class="chip c-${FuncViews.category(doc, index)}">${escapeHtml(name)}</span> ${escapeHtml(kind.name)}`, small: "", run: () => run(index) });
		});
		return items.sort((a, b) => a.score - b.score);
	}

	// `o` and `O`, or a double click on a hole: choose what goes there
	app.openPrompt = (row, where) => {
		if (row < 0) return;
		if (!where) return openHole(row);
		// the nearest list around the node, where the prompt then offers what that list takes
		let target = null;
		for (let at = row; at >= 0 && doc.parent(at) >= 0 && !target; at = doc.parent(at)) {
			const parent = doc.parent(at), field = doc.field(at);
			if (doc.schema.kinds[doc.kind(parent)].fields[field].kind === 2) target = { parentRow: parent, field, index: doc.item(at) + (where === "after" ? 1 : 0) };
		}
		if (!target) return toast("nothing to insert beside");
		showPrompt({
			row, placeholder: "what to insert", hint: "enter inserts · esc closes",
			build: (query) => kindItems(target.parentRow, target.field, query, (kind) => app.apply(() => doc.insert(kind, doc.uid(target.parentRow), target.field, target.index))),
		});
	};

	function openHole(row) {
		const parentRow = doc.parent(row);
		if (parentRow < 0) return;
		const field = doc.field(row);
		showPrompt({
			row, placeholder: "type an expression, or pick a node", hint: "text is read in the syntax you are using",
			build: (query) => {
				const items = kindItems(parentRow, field, query, (kind) => app.apply(() => doc.insert(kind, doc.uid(parentRow), field, 0)));
				if (query.trim()) items.unshift({ html: `<code>${escapeHtml(query)}</code>`, small: "as written", run: (text) => fillHoleWithText(row, text) });
				return items;
			},
		});
	}

	// the hole's place in the text is replaced by what was typed, and the whole thing read again: if it does not read, nothing changed
	function fillHoleWithText(row, typed) {
		const text = doc.text;
		const from = doc.indexOfByte(doc.start(row)), to = doc.indexOfByte(doc.end(row));
		const result = doc.open(text.slice(0, from) + typed + text.slice(to), doc.view);
		if (result !== 0) { doc.undo(); toast("that does not read here"); }
		redraw(true);
		persist();
	}

	// the `+` of a field in the diagram: choose what to put there
	app.openInsert = (parentRow, field, index) => {
		showPrompt({
			row: parentRow, placeholder: "what to add", hint: "enter adds · esc closes",
			build: (query) => kindItems(parentRow, field, query, (kind) => app.apply(() => doc.insert(kind, doc.uid(parentRow), field, index))),
		});
	};

	// `/` in the tree: jump to a node by its kind or its name
	app.findPrompt = () => {
		showPrompt({
			row: app.selectedRow(), placeholder: "kind or name", hint: "enter jumps",
			build: (query) => {
				const wanted = query.trim().toLowerCase();
				if (!wanted) return [];
				const found = [];
				for (let row = 0; row < doc.n && found.length < 14; row++) {
					const name = FuncViews.label(doc.kindName(row)), atom = doc.atom(row);
					if (!(atom.toLowerCase().includes(wanted) || name.toLowerCase().startsWith(wanted))) continue;
					found.push({ html: `<span class="chip c-${FuncViews.category(doc, doc.kind(row))}">${escapeHtml(name)}</span> ${escapeHtml(atom.slice(0, 30))}`, small: "line " + (doc.text.slice(0, doc.indexOfByte(doc.start(row))).split("\n").length), run: () => app.select(doc.uid(row), "find") });
				}
				return found;
			},
		});
	};

	// ---- side column clicks ----

	$("inspector").addEventListener("click", (event) => {
		const link = event.target.closest("a[data-uid]");
		if (link) app.select(Number(link.dataset.uid), "inspector");
	});
	$("problems").addEventListener("click", (event) => {
		const entry = event.target.closest("[data-problem]");
		if (!entry) return;
		const problem = doc.problems[Number(entry.dataset.problem)];
		const row = doc.nodeAt(problem.start);
		if (row >= 0) app.select(doc.uid(row), "problems");
		code.reveal(row, true);
	});

	// ---- examples and links: the same #from=<view>&code=<base64url> as the playground ----

	const encode = (text) => btoa(String.fromCharCode(...new TextEncoder().encode(text))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
	const decode = (text) => new TextDecoder().decode(Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0)));
	const examples = globalThis.FuncExamples || [];
	$("example").innerHTML = '<option value="">(mine)</option>' + examples.map((example, index) => `<option value="${index}">${escapeHtml(example.name)}</option>`).join("");
	$("example").addEventListener("change", (event) => {
		const example = examples[Number(event.target.value)];
		if (!example) return;
		const view = doc.view;
		if (doc.open(example.source, example.syntax || "odin") < 0 || doc.setView(view) !== 0) { toast("could not open that example"); return; }
		doc.undoStack.length = 0;
		$("view").value = doc.view;
		redraw(true);
		persist();
	});
	$("share").addEventListener("click", () => {
		const link = location.origin + location.pathname + "#" + new URLSearchParams({ from: doc.view, code: encode(doc.text) });
		history.replaceState(null, "", link);
		if (navigator.clipboard) navigator.clipboard.writeText(link).then(() => toast("link copied"), () => toast("link is in the address bar"));
		else toast("link is in the address bar");
	});

	// ---- start ----

	buildPalette();
	let saved = null;
	try { saved = JSON.parse(localStorage.getItem("funC.editor") || "null"); } catch (error) { saved = null; }
	const fresh = new URLSearchParams(location.search).has("fresh");
	let opened = -1;
	if (saved && !fresh && saved.text) opened = doc.open(saved.text, saved.view || "rust");
	const shared = new URLSearchParams(location.hash.slice(1));
	if (shared.get("code")) {
		try { opened = doc.open(decode(shared.get("code")), shared.get("from") || "odin"); } catch (error) { opened = -1; }
	}
	if (opened < 0) { doc.open(SEED, "odin"); doc.setView("rust"); }
	doc.undoStack.length = 0;
	$("view").value = doc.view;
	setLayout("split");
	setStyle("blocks");
	setVim(false);
	redraw(true);
	const first = doc.children[0].find((row) => doc.kindName(row) === "proc");
	if (first !== undefined) app.select(doc.uid(first), "start");
	window.funC = { app, doc, code, structure, diagram, map, FuncViews };
})();
