// The diagram: the tree drawn as boxes and arrows, left to right. A box is a node, with a row for each of its fields; an arrow
// leaves the row of the field and ends at the box it holds. It is edited like the other panes (it asks the app for every change):
// drag a box onto a row to put it in that field, or beside another box to put it in that list; double click a name to rename it;
// the `+` on a row adds a node there; keys are the tree's.
//
// A diagram of a whole program is too much to read, so it shows one declaration (the one with the selection) or, when the file is
// small, the file. Deep nodes fold themselves when there would be too many boxes, and a click on the fold opens them.
(function (root) {
	const escapeHtml = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
	const WIDTH = 176, HEAD = 28, PORT = 21, GAP_X = 64, GAP_Y = 12, MOST_BOXES = 260;

	class Diagram {
		constructor(host, app, structure) {
			this.host = host;
			this.app = app;
			this.doc = app.doc;
			this.structure = structure;
			this.scale = 1;
			this.scope = "declaration"; // or "file"
			this.collapsed = new Set(); // folded by the person
			this.expanded = new Set(); // opened by the person, though they would have folded themselves
			this.boxes = new Map(); // uid: where its box is
			this.rootRow = 0;
			this.visible = false;
			host.innerHTML = `<div class="dbar"><span class="seg"><button data-d="declaration" title="the declaration with the selection">One declaration</button><button data-d="file" title="everything">Whole file</button></span>` +
				`<span class="seg"><button data-d="out" title="zoom out">−</button><button data-d="in" title="zoom in">+</button><button data-d="fit" title="fit it in the pane">fit</button></span><span class="dim" id="diagram-note"></span></div>` +
				`<div class="dscroll" tabindex="0"><div class="dcanvas"><svg class="dedges"><defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto"><path d="M0,0 L10,5 L0,10 z" fill="currentColor"/></marker></defs><g></g></svg><div class="dnodes"></div></div></div>`;
			this.scroller = host.querySelector(".dscroll");
			this.canvas = host.querySelector(".dcanvas");
			this.edges = host.querySelector(".dedges g");
			this.svg = host.querySelector(".dedges");
			this.nodes = host.querySelector(".dnodes");
			host.querySelector(".dbar").addEventListener("click", (event) => this.bar(event));
			this.scroller.addEventListener("pointerdown", (event) => this.pointerDown(event));
			this.scroller.addEventListener("dblclick", (event) => this.doubleClick(event));
			this.scroller.addEventListener("keydown", (event) => this.key(event));
			this.scroller.addEventListener("wheel", (event) => this.wheel(event), { passive: false });
			this.scroller.addEventListener("focus", () => app.focus("tree"));
		}

		show(on) {
			this.visible = on;
			if (on) this.render();
		}

		bar(event) {
			const what = event.target.dataset.d;
			if (!what) return;
			if (what === "declaration" || what === "file") { this.scope = what; this.render(); this.reveal(this.app.selectedRow()); }
			else if (what === "in") this.zoom(1.2);
			else if (what === "out") this.zoom(1 / 1.2);
			else this.fit();
		}

		// ---- what is shown ----

		// the node the diagram starts at: the top-level declaration around the selection, or the file
		scopeRow() {
			const doc = this.doc;
			if (this.scope === "file") return 0;
			let row = this.app.selectedRow();
			if (row <= 0) return doc.children[0].length === 1 || doc.n < 120 ? 0 : (doc.children[0][0] ?? 0);
			while (doc.parent(row) > 0) row = doc.parent(row);
			return row;
		}

		// how deep to open: as deep as keeps the boxes few enough to read
		depthLimit(rootRow) {
			const doc = this.doc;
			const depth = new Map([[rootRow, 0]]);
			const counts = [];
			for (let row = rootRow; row <= doc.last[rootRow]; row++) {
				const level = row === rootRow ? 0 : depth.get(doc.parent(row)) + 1;
				depth.set(row, level);
				counts[level] = (counts[level] || 0) + 1;
			}
			let total = 0;
			for (let level = 0; level < counts.length; level++) {
				total += counts[level];
				if (total > MOST_BOXES && level > 0) return level - 1;
			}
			return Infinity;
		}

		isFolded(row, depth, limit) {
			const uid = this.doc.uid(row);
			if (this.collapsed.has(uid)) return true;
			return depth >= limit && !this.expanded.has(uid);
		}

		// a box for every node that shows, with its field rows and the boxes it points at
		build(rootRow) {
			const doc = this.doc;
			const limit = this.depthLimit(rootRow);
			const make = (row, depth) => {
				const fields = doc.schema.kinds[doc.kind(row)].fields;
				const box = { row, depth, ports: [], kids: [], folded: false };
				const folded = doc.children[row].length > 0 && this.isFolded(row, depth, limit);
				box.folded = folded;
				fields.forEach((field, index) => {
					if (field.kind === 0) return;
					const items = doc.children[row].filter((kid) => doc.field(kid) === index);
					if (field.kind === 2 && field.optional && !items.length) return;
					const port = { field: index, name: field.name, list: field.kind === 2, count: items.length, absent: !items.length };
					box.ports.push(port);
					if (!folded) for (const kid of items) box.kids.push({ port: box.ports.length - 1, box: make(kid, depth + 1) });
				});
				box.height = HEAD + box.ports.length * PORT + 4;
				return box;
			};
			return make(rootRow, 0);
		}

		measure(box) {
			let span = 0;
			for (const kid of box.kids) { this.measure(kid.box); span += kid.box.span + GAP_Y; }
			span = Math.max(span - GAP_Y, 0);
			box.kidsSpan = span;
			box.span = Math.max(box.height, span);
		}

		place(box, left, top) {
			box.x = left;
			let at = top + (box.span - box.kidsSpan) / 2;
			for (const kid of box.kids) { this.place(kid.box, left + WIDTH + GAP_X, at); at += kid.box.span + GAP_Y; }
			if (box.kids.length) {
				const first = box.kids[0].box, last = box.kids[box.kids.length - 1].box;
				box.y = (first.y + first.height / 2 + last.y + last.height / 2) / 2 - box.height / 2;
			} else box.y = top + (box.span - box.height) / 2;
		}

		// ---- drawing ----

		render() {
			if (!this.visible) return;
			const doc = this.doc;
			if (doc.n === 0) { this.nodes.innerHTML = ""; this.edges.innerHTML = ""; return; }
			this.rootRow = this.scopeRow();
			this.bad = new Map();
			for (const problem of doc.problems) {
				const row = doc.nodeAt(problem.start);
				if (row >= 0 && (!this.bad.has(row) || problem.severity < this.bad.get(row).severity)) this.bad.set(row, problem);
			}
			const tree = this.build(this.rootRow);
			this.measure(tree);
			this.place(tree, 20, 20);
			let html = "", paths = "", right = 0, bottom = 0;
			this.boxes.clear();
			const draw = (box) => {
				html += this.boxHtml(box);
				this.boxes.set(doc.uid(box.row), box);
				right = Math.max(right, box.x + WIDTH);
				bottom = Math.max(bottom, box.y + box.height);
				for (const kid of box.kids) {
					const x1 = box.x + WIDTH, y1 = box.y + HEAD + kid.port * PORT + PORT / 2;
					const x2 = kid.box.x, y2 = kid.box.y + HEAD / 2;
					const bend = Math.max(24, (x2 - x1) / 2);
					paths += `<path data-to="${doc.uid(kid.box.row)}" d="M${x1},${y1} C${x1 + bend},${y1} ${x2 - bend},${y2} ${x2 - 2},${y2}" marker-end="url(#arrow)"/>`;
					draw(kid.box);
				}
			};
			draw(tree);
			this.size = { width: right + 40, height: bottom + 40 };
			this.nodes.innerHTML = html;
			this.edges.innerHTML = paths;
			this.svg.setAttribute("width", this.size.width);
			this.svg.setAttribute("height", this.size.height);
			this.canvas.style.width = this.size.width + "px";
			this.canvas.style.height = this.size.height + "px";
			this.applyScale();
			for (const button of this.host.querySelectorAll(".dbar [data-d=declaration], .dbar [data-d=file]")) button.classList.toggle("on", button.dataset.d === this.scope);
			const shown = this.boxes.size;
			this.host.querySelector("#diagram-note").textContent = shown + " of " + (doc.last[this.rootRow] - this.rootRow + 1) + " nodes";
			this.mark();
		}

		boxHtml(box) {
			const doc = this.doc;
			const row = box.row, uid = doc.uid(row), name = doc.kindName(row), atom = doc.atom(row);
			const cat = FuncViews.category(doc, doc.kind(row));
			const hole = doc.isHole(row);
			const problem = this.bad.get(row);
			let head = "";
			if (doc.children[row].length) head += `<span class="tog" data-act="dtoggle" title="${box.folded ? "open" : "fold"}">${box.folded ? "▸" : "▾"}</span>`;
			head += hole ? `<span class="hole" data-edit>?</span>` : `<span class="chip">${escapeHtml(FuncViews.label(name))}</span>` + (atom ? `<span class="a" data-edit title="${escapeHtml(atom)}">${escapeHtml(atom.length > 16 ? atom.slice(0, 15) + "…" : atom)}</span>` : "");
			if (box.folded) head += `<span class="dim fold">+${doc.last[row] - row}</span>`;
			if (problem) head += `<span class="${problem.severity === 2 ? "warn-dot" : "err-dot"}" title="${escapeHtml(problem.message)}">●</span>`;
			const ports = box.ports.map((port) => `<div class="port${port.absent ? " absent" : ""}" data-parent="${uid}" data-field="${port.field}" data-list="${port.list ? 1 : 0}" style="height:${PORT}px">` +
				`<span class="pl">${escapeHtml(port.name)}</span>${port.list && port.count ? `<span class="pc">${port.count}</span>` : ""}` +
				`${port.list || port.absent ? `<b class="padd" data-act="dadd" title="add a node here">+</b>` : ""}</div>`).join("");
			return `<div class="dn c-${cat}" data-uid="${uid}" style="left:${box.x}px;top:${box.y}px;width:${WIDTH}px;height:${box.height}px"><div class="dh own" style="height:${HEAD}px">${head}</div>${ports}</div>`;
		}

		// the selection is a class, and the arrows from it up to the file are drawn heavier
		mark() {
			const doc = this.doc;
			this.nodes.querySelectorAll(".dn.sel").forEach((element) => element.classList.remove("sel"));
			this.edges.querySelectorAll("path.hot").forEach((element) => element.classList.remove("hot"));
			const row = this.app.selectedRow();
			if (row < 0) return;
			this.nodes.querySelector(`.dn[data-uid="${doc.uid(row)}"]`)?.classList.add("sel");
			for (let at = row; at >= 0; at = doc.parent(at)) this.edges.querySelector(`path[data-to="${doc.uid(at)}"]`)?.classList.add("hot");
		}

		// the selection moved: show the declaration it is in, and bring its box into view
		onSelect(row) {
			if (!this.visible) return;
			if (row < 0) return this.mark();
			const root = this.scopeRow();
			if (root !== this.rootRow || !this.boxes.has(this.doc.uid(row))) this.render();
			else this.mark();
			this.reveal(row);
		}

		reveal(row) {
			if (!this.visible || row < 0) return;
			this.nodes.querySelector(`.dn[data-uid="${this.doc.uid(row)}"]`)?.scrollIntoView({ block: "nearest", inline: "nearest" });
		}

		// ---- zoom ----

		applyScale() {
			this.canvas.style.transform = `scale(${this.scale})`;
			this.canvas.style.transformOrigin = "0 0";
			this.scroller.firstElementChild.style.marginRight = this.size ? (this.size.width * (this.scale - 1)) + "px" : "0";
			this.scroller.firstElementChild.style.marginBottom = this.size ? (this.size.height * (this.scale - 1)) + "px" : "0";
		}

		zoom(factor) {
			this.scale = Math.min(2, Math.max(0.2, this.scale * factor));
			this.applyScale();
		}

		fit() {
			if (!this.size) return;
			const box = this.scroller.getBoundingClientRect();
			this.scale = Math.min(1, (box.width - 8) / this.size.width, (box.height - 8) / this.size.height);
			this.applyScale();
			this.scroller.scrollTo(0, 0);
		}

		wheel(event) {
			if (!event.ctrlKey && !event.metaKey) return;
			event.preventDefault();
			this.zoom(event.deltaY < 0 ? 1.1 : 1 / 1.1);
		}

		// ---- pointer ----

		pointerDown(event) {
			if (event.button !== 0 || event.target.closest("input")) return;
			const doc = this.doc;
			this.scroller.focus({ preventScroll: true });
			const toggle = event.target.closest("[data-act=dtoggle]");
			if (toggle) {
				const row = doc.rowOfUid(Number(toggle.closest(".dn").dataset.uid));
				const uid = doc.uid(row);
				const box = this.boxes.get(uid);
				if (box && box.folded) { this.collapsed.delete(uid); this.expanded.add(uid); } else { this.expanded.delete(uid); this.collapsed.add(uid); }
				this.render();
				return;
			}
			const add = event.target.closest("[data-act=dadd]") || event.target.closest(".port.absent");
			if (add) {
				event.preventDefault(); // or the mouse press moves the focus off the prompt that opens
				const port = add.closest(".port");
				const parentRow = doc.rowOfUid(Number(port.dataset.parent)), field = Number(port.dataset.field);
				const count = doc.children[parentRow].filter((kid) => doc.field(kid) === field).length;
				this.app.openInsert(parentRow, field, count);
				return;
			}
			const head = event.target.closest(".dh");
			const node = event.target.closest(".dn");
			if (!node) return this.pan(event);
			const uid = Number(node.dataset.uid);
			this.app.select(uid, "diagram");
			if (!head) return;
			const start = { x: event.clientX, y: event.clientY };
			const move = (next) => {
				if (Math.hypot(next.clientX - start.x, next.clientY - start.y) < 5) return;
				removeEventListener("pointermove", move);
				removeEventListener("pointerup", up);
				this.structure.beginDrag({ uid }, this.structure.labelOf(uid), next, this);
			};
			const up = () => { removeEventListener("pointermove", move); removeEventListener("pointerup", up); };
			addEventListener("pointermove", move);
			addEventListener("pointerup", up);
		}

		// drag the background to move around
		pan(event) {
			const origin = { x: event.clientX, y: event.clientY, left: this.scroller.scrollLeft, top: this.scroller.scrollTop };
			const move = (next) => {
				this.scroller.scrollLeft = origin.left - (next.clientX - origin.x);
				this.scroller.scrollTop = origin.top - (next.clientY - origin.y);
			};
			const up = () => { removeEventListener("pointermove", move); removeEventListener("pointerup", up); };
			addEventListener("pointermove", move);
			addEventListener("pointerup", up);
		}

		// ---- dropping on the diagram (the drag itself is the tree pane's) ----

		// a row takes the node into its field; a box takes it beside itself, in the list it is in
		targetAt(x, y, payload) {
			const doc = this.doc;
			const under = document.elementFromPoint(x, y);
			if (!under || !this.host.contains(under)) return null;
			const port = under.closest(".port");
			if (port) {
				const parentRow = doc.rowOfUid(Number(port.dataset.parent)), field = Number(port.dataset.field);
				if (this.structure.legal(parentRow, field, payload)) {
					const list = port.dataset.list === "1";
					return { parentRow, field, index: list ? doc.children[parentRow].filter((kid) => doc.field(kid) === field).length : 0, element: port, how: list ? "into" : "replace" };
				}
			}
			for (let element = under.closest(".dn"); element; element = element.parentElement?.closest(".dn")) {
				const row = doc.rowOfUid(Number(element.dataset.uid));
				if (row < 0 || (payload.uid && doc.rowOfUid(payload.uid) === row)) return null;
				const parentRow = doc.parent(row);
				if (parentRow < 0) return null;
				const field = doc.field(row);
				if (!this.structure.legal(parentRow, field, payload)) return null;
				if (doc.schema.kinds[doc.kind(parentRow)].fields[field].kind === 1) return { parentRow, field, index: 0, element, how: "replace", whole: true };
				const rect = element.getBoundingClientRect();
				const after = y > rect.top + rect.height / 2;
				return { parentRow, field, index: doc.item(row) + (after ? 1 : 0), element, how: after ? "after" : "before", whole: true };
			}
			return null;
		}

		showTarget(target) {
			this.structure.showTarget(target);
		}

		// ---- editing a name ----

		doubleClick(event) {
			const editable = event.target.closest("[data-edit]");
			if (!editable) return;
			const row = this.doc.rowOfUid(Number(editable.closest(".dn").dataset.uid));
			if (row >= 0) { event.preventDefault(); this.edit(row, editable); }
		}

		edit(row, element) {
			const doc = this.doc;
			if (row < 0) return;
			if (doc.isHole(row)) return this.app.openPrompt(row);
			if (!doc.atom(row)) return;
			element = element || this.nodes.querySelector(`.dn[data-uid="${doc.uid(row)}"] [data-edit]`);
			if (!element) return;
			const uid = doc.uid(row);
			const input = document.createElement("input");
			input.className = "edit-in";
			input.value = doc.atom(row);
			input.size = Math.max(6, Math.min(input.value.length + 1, 18));
			element.replaceChildren(input);
			input.focus();
			input.select();
			let finished = false;
			const finish = (keep) => {
				if (finished) return;
				finished = true;
				if (keep && input.value !== doc.atom(doc.rowOfUid(uid))) this.app.apply(() => doc.setAtom(uid, input.value));
				else this.render();
				this.scroller.focus({ preventScroll: true });
			};
			input.addEventListener("keydown", (event) => {
				event.stopPropagation();
				if (event.key === "Enter") finish(true);
				else if (event.key === "Escape") finish(false);
			});
			input.addEventListener("blur", () => finish(true));
		}

		// ---- keys: the tree's, with folding and renaming done here ----

		key(event) {
			if (event.target.closest("input")) return;
			const row = this.app.selectedRow();
			const doc = this.doc;
			const key = event.key;
			if (row >= 0 && !event.ctrlKey && !event.metaKey) {
				const uid = doc.uid(row);
				if (key === "Enter" || key === "i" || key === "a") { event.preventDefault(); return this.edit(row); }
				if (key === " ") {
					event.preventDefault();
					const box = this.boxes.get(uid);
					if (box && box.folded) { this.collapsed.delete(uid); this.expanded.add(uid); } else { this.expanded.delete(uid); this.collapsed.add(uid); }
					return this.render();
				}
				if (key === "h" || key === "ArrowLeft") { event.preventDefault(); return this.structure.go(doc.parent(row)); }
				if (key === "l" || key === "ArrowRight") { event.preventDefault(); const box = this.boxes.get(uid); if (box && box.folded) { this.collapsed.delete(uid); this.expanded.add(uid); this.render(); } else if (doc.children[row].length) this.structure.go(doc.children[row][0]); return; }
			}
			this.structure.key(event);
		}
	}

	root.Diagram = Diagram;
})(typeof window !== "undefined" ? window : globalThis);
