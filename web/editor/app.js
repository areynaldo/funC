// The page: loads the module, owns the one document and what is selected, and connects the panes to it.
// The text on the left is where the program is written. The pane on the right shows the same tree some way: an outline, a diagram, a
// map, or the program transformed (C89, macros expanded, loops unrolled, calls written as methods). Every pane asks the app to change
// things (`apply`, `textChanged`, `select`) and the app redraws what is shown, so no pane knows of another.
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

#macro twice :: proc(x: expr) -> expr {
	return x + x
}

distance2 :: proc(a: Point, b: Point) -> int {
	dx := a.x - b.x
	dy := a.y - b.y
	return dx * dx + dy * dy
}

main :: proc() {
	sky := Color{r = 90, g = 160, b = 255}
	// the metadata in front of a declaration says how to show it: here, as a table
	#view("table", "Waypoints") waypoints := []Point{Point{x = 1, y = 2}, Point{x = 4, y = 6}, Point{x = 9, y = 1}}
	total := 0
	for p in waypoints {
		total += distance2(p, Point{x = 0, y = 0})
	}
	for i in 0 ..< 3 {
		fmt.println(twice(i))
	}
	if total < LIMIT {
		fmt.println(total)
	}
	fmt.println(sky.r)
}
`;

	const status = $("status");
	const doc = await FuncDoc.load("../func.wasm");
	const language = doc.language;
	const app = { doc, selUid: -1, focused: "code", vim: false, shown: "outline" };
	let toastTimer = 0;
	let saveTimer = 0;

	// ---- the things the panes call ----

	app.selectedRow = () => (app.selUid < 0 ? -1 : doc.rowOfUid(app.selUid));
	app.focus = (which) => { app.focused = which; };
	app.focusText = () => code.focus();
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
		if (app.shown === "map") map.render();
		if (row < 0) return;
		if (from !== "tree" && app.shown === "outline") structure.reveal(row);
		if (from !== "diagram" && app.shown === "diagram") diagram.reveal();
		if (from !== "code") code.reveal(row, false);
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

	// the person typed in the text: read it, and show the other pane what it says
	app.textChanged = (text, group) => {
		const result = doc.open(text, doc.view, group);
		if (result < 0) status.textContent = "can't read this";
		redraw();
		persist();
	};

	// an edit of the tree (dragging a node in the outline), written back into the text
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

	// ---- drawing ----

	const OUTPUTS = new Set(["c89", "func", "expanded", "unrolled", "method", "pipe"]);

	// the transformed program: the same tree, written another way (only worked out while it is shown)
	function renderOutput() {
		const started = performance.now();
		const result = language.convert(doc.text, doc.view, app.shown);
		$("output-text").textContent = result.text || "";
		$("output-problems").innerHTML = result.problems.map((line) => `<div class="bad">${escapeHtml(line)}</div>`).join("");
		$("show-note").textContent = `${(performance.now() - started).toFixed(1)} ms`;
	}

	function renderShown() {
		if (app.shown === "outline") structure.render();
		else if (app.shown === "diagram") diagram.render();
		else if (app.shown === "map") map.render();
		else renderOutput();
	}

	function redraw(forget) {
		code.sync();
		renderShown();
		renderProblems();
		const errors = doc.problems.filter((problem) => problem.severity < 2).length;
		const warnings = doc.problems.length - errors;
		status.className = "status" + (errors ? " bad" : "");
		status.textContent = doc.syntaxErrors ? `${doc.syntaxErrors} syntax error${doc.syntaxErrors > 1 ? "s" : ""}` : errors ? `${errors} problem${errors > 1 ? "s" : ""}` : warnings ? `ok · ${warnings} warning${warnings > 1 ? "s" : ""}` : "ok";
		$("undo").disabled = doc.undoStack.length === 0;
		$("redo").disabled = doc.redoStack.length === 0;
	}

	function renderProblems() {
		const box = $("problems");
		box.hidden = doc.problems.length === 0;
		box.innerHTML = doc.problems.map((problem, index) => {
			const line = doc.text.slice(0, doc.indexOfByte(problem.start)).split("\n").length;
			return `<div class="problem ${problem.severity === 2 ? "w" : "e"}" data-problem="${index}"><b>${line}</b> ${escapeHtml(problem.message)}</div>`;
		}).join("");
	}

	function persist() {
		clearTimeout(saveTimer);
		saveTimer = setTimeout(() => {
			try { localStorage.setItem("funC.editor", JSON.stringify({ text: doc.text, view: doc.view, shown: app.shown })); } catch (error) { /* private mode: nothing to keep */ }
		}, 300);
	}

	// ---- panes ----

	const code = new CodePane($("code"), app);
	const structure = new Structure($("structure"), app);
	const diagram = new Diagram($("diagram"), app);
	const map = new MapView($("map"), app);

	function setShown(name) {
		if (!OUTPUTS.has(name) && !["outline", "diagram", "map"].includes(name)) name = "outline";
		app.shown = name;
		$("show").value = name;
		$("structure").hidden = name !== "outline";
		$("diagram").hidden = name !== "diagram";
		$("map-box").hidden = name !== "map";
		$("output").hidden = !OUTPUTS.has(name);
		$("show-note").textContent = "";
		diagram.setVisible(name === "diagram");
		renderShown();
		persist();
	}
	$("show").addEventListener("change", (event) => setShown(event.target.value));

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
		const shows = { tree: "outline", outline: "outline", diagram: "diagram", graph: "diagram", map: "map", c: "c89", c89: "c89", expand: "expanded", expanded: "expanded", unroll: "unrolled", unrolled: "unrolled" };
		if (["view", "syntax", "v"].includes(name) && argument) return switchView(argument);
		if (name === "set" && argument.startsWith("syntax=")) return switchView(argument.slice(7));
		if (name === "show" && argument) return setShown(shows[argument] || argument);
		if (viewNames.includes(name)) return switchView(name);
		if (shows[name]) return setShown(shows[name]);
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

	$("problems").addEventListener("click", (event) => {
		const entry = event.target.closest("[data-problem]");
		if (!entry) return;
		const row = doc.nodeAt(doc.problems[Number(entry.dataset.problem)].start);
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
		app.selUid = -1;
		redraw(true);
		persist();
	});
	$("share").addEventListener("click", () => {
		const link = location.origin + location.pathname + "#" + new URLSearchParams({ from: doc.view, show: app.shown, code: encode(doc.text) });
		history.replaceState(null, "", link);
		if (navigator.clipboard) navigator.clipboard.writeText(link).then(() => toast("link copied"), () => toast("link is in the address bar"));
		else toast("link is in the address bar");
	});

	// ---- start ----

	let saved = null;
	try { saved = JSON.parse(localStorage.getItem("funC.editor") || "null"); } catch (error) { saved = null; }
	const fresh = new URLSearchParams(location.search).has("fresh");
	let opened = -1;
	let shown = "outline";
	if (saved && !fresh && saved.text) { opened = doc.open(saved.text, saved.view || "rust"); shown = saved.shown || shown; }
	const shared = new URLSearchParams(location.hash.slice(1));
	if (shared.get("code")) {
		try { opened = doc.open(decode(shared.get("code")), shared.get("from") || "odin"); } catch (error) { opened = -1; }
		if (shared.get("show")) shown = shared.get("show");
	}
	if (opened < 0) { doc.open(SEED, "odin"); doc.setView("rust"); }
	doc.undoStack.length = 0;
	$("view").value = doc.view;
	setVim(false);
	setShown(shown);
	redraw(true);
	const first = doc.children[0].find((row) => doc.kindName(row) === "proc");
	if (first !== undefined) app.select(doc.uid(first), "start");
	window.funC = { app, doc, code, structure, diagram, map, FuncViews };
})();
