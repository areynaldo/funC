// The tree pane: the program as nodes, in two looks (an outline with one node a line, and nested blocks where custom views
// apply), and the editing that goes with it: select, edit a name, drag a node to another place, keys.
//
// Everything on screen is built as one string and set at once, and every event is handled once on the pane (delegation), so
// a few thousand nodes cost a few milliseconds and no per-node listeners. A node is an element with `data-uid`; a place that
// takes nodes but has none yet is a `.n-empty` with the parent's uid and the field.
(function (root) {
	const escapeHtml = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
	const { label, category, TEMPLATES, VERTICAL, LINE_KINDS } = FuncViews;

	// what a box says in its header: its name and what it is made of, apart from the lines below it
	const HEADS = {
		file: "{package}", proc: "{name}({parameters})‹ → {result}›", proc_literal: "({parameters})‹ → {result}›", struct: "{name}‹({parameters})›",
		union: "{name}‹({parameters})›", enum: "{name}", if: "{condition}", else_if: "{condition}", while: "{condition}",
		for_range: "{variable} in {from} … {to}", for_through: "{variable} in {from} … {to} (inclusive)", for_each: "{variable} in {collection}",
		for_pair: "{variables} in {collection}", switch: "{subject}", type_switch: "{binding} in {subject}", case: "{values}",
		no_bounds_check: "", directive: "{name}({arguments})",
	};
	// statements whose template does not already say what they are
	const NEEDS_CHIP = new Set(["return", "expr", "defer", "break", "continue", "import", "directive"]);

	class Structure {
		constructor(host, app) {
			this.host = host;
			this.app = app;
			this.doc = app.doc;
			this.mode = "tree"; // tree: an outline, blocks: nested blocks
			this.collapsed = new Set();
			this.shell = null; // the html around the declarations, as last drawn
			this.cache = new Map(); // declaration uid: the element built for it, and what it was built from
			this.slots = false;
			this.useViews = true;
			this.pressed = null;
			this.dragging = null;
			this.pendingKey = "";
			this.yanked = 0;
			this.ghost = document.getElementById("ghost");
			this.dropmark = document.getElementById("dropmark");
			this.context = {
				doc: this.doc,
				esc: escapeHtml,
				child: (row) => this.blockHtml(row),
				plain: (row) => this.blockHtml(row, true),
			};
			host.addEventListener("pointerdown", (event) => this.pointerDown(event));
			host.addEventListener("click", (event) => this.viewEvent("click", event));
			host.addEventListener("change", (event) => this.viewEvent("change", event));
			host.addEventListener("input", (event) => this.viewEvent("input", event));
			host.addEventListener("dblclick", (event) => this.doubleClick(event));
			host.addEventListener("keydown", (event) => this.key(event));
			host.addEventListener("focus", () => app.focus("tree"));
		}

		// ---- drawing ----

		render(forget) {
			const doc = this.doc;
			this.host.className = "pane mode-" + this.mode;
			if (doc.n === 0) { this.host.innerHTML = ""; this.cache.clear(); this.shell = null; return; }
			this.bad = new Map();
			for (const problem of doc.problems) {
				const row = doc.nodeAt(problem.start);
				if (row >= 0 && (!this.bad.has(row) || problem.severity < this.bad.get(row).severity)) this.bad.set(row, problem);
			}
			const look = this.mode + (this.useViews ? "+views" : "");
			if (forget || look !== this.look) { this.cache.clear(); this.look = look; this.shell = null; }
			const scroll = this.host.scrollTop;
			// the file around the declarations is small; each declaration is kept as it was while its text, problems and folds are
			this.slots = true;
			const shell = this.mode === "tree" ? this.treeHtml(0, "") : this.blockHtml(0);
			this.slots = false;
			const built = (row) => {
				const holder = document.createElement("template");
				holder.innerHTML = this.mode === "tree" ? this.treeHtml(row, "") : this.blockHtml(row);
				const element = holder.content.firstElementChild;
				element.classList.add("decl");
				return element;
			};
			const uids = doc.children[0].map((row) => doc.uid(row));
			const same = shell === this.shell && uids.length === this.cache.size && uids.every((uid) => this.cache.has(uid));
			const fresh = new Map();
			if (same) {
				// nothing around the declarations changed: swap the ones that did
				for (const uid of uids) {
					const row = doc.rowOfUid(uid), key = this.declarationKey(row), entry = this.cache.get(uid);
					if (entry.key === key) { fresh.set(uid, entry); continue; }
					const replacement = { key, element: built(row) };
					entry.element.replaceWith(replacement.element);
					fresh.set(uid, replacement);
				}
			} else {
				this.host.innerHTML = shell;
				for (const slot of Array.from(this.host.querySelectorAll("i[data-slot]"))) {
					const uid = Number(slot.dataset.slot);
					const row = doc.rowOfUid(uid), key = this.declarationKey(row);
					let entry = this.cache.get(uid);
					if (!entry || entry.key !== key) entry = { key, element: built(row) };
					fresh.set(uid, entry);
					slot.replaceWith(entry.element);
				}
			}
			this.shell = shell;
			this.cache = fresh;
			this.host.scrollTop = scroll;
			this.mark();
		}

		// what a declaration looks like depends on its text, on the problems inside it and on which of its parts are folded
		declarationKey(row) {
			const doc = this.doc;
			const from = doc.indexOfByte(doc.start(row)), to = doc.indexOfByte(doc.end(row));
			let key = doc.text.slice(from, to);
			for (const problem of doc.problems) if (problem.start >= doc.start(row) && problem.start < doc.end(row)) key += "\u0001" + (problem.start - doc.start(row)) + problem.message;
			for (const uid of this.collapsed) { const at = doc.rowOfUid(uid); if (at >= row && at <= doc.last[row]) key += "\u0002" + uid; }
			return key;
		}

		// the selection is a class, so selecting does not rebuild the pane
		mark() {
			this.host.querySelectorAll(".n.sel").forEach((element) => element.classList.remove("sel"));
			const row = this.app.selectedRow();
			if (row < 0) return;
			const element = this.element(this.doc.uid(row));
			if (element) element.classList.add("sel");
		}

		element(uid) { return this.host.querySelector(`.n[data-uid="${uid}"]`); }

		reveal(row) {
			const element = row >= 0 ? this.element(this.doc.uid(row)) : null;
			if (element) (element.querySelector(":scope > .own") || element).scrollIntoView({ block: "nearest", inline: "nearest" });
		}

		problemDot(row) {
			const problem = this.bad.get(row);
			if (!problem) return "";
			return `<span class="${problem.severity === 2 ? "warn-dot" : "err-dot"}" title="${escapeHtml(problem.message)}">●</span>`;
		}

		// ---- the outline ----

		treeHtml(row, fieldName) {
			const doc = this.doc;
			if (this.slots && doc.parent(row) === 0) return `<i data-slot="${doc.uid(row)}"></i>`;
			const kind = doc.kind(row), name = doc.kindName(row), uid = doc.uid(row);
			const kids = doc.children[row];
			const collapsed = this.collapsed.has(uid);
			const atom = doc.atom(row);
			const hole = doc.isHole(row);
			let html = `<div class="n t c-${category(doc, kind)}${collapsed ? " collapsed" : ""}" data-uid="${uid}"><div class="own row">`;
			html += kids.length ? `<span class="tog" data-act="toggle">${collapsed ? "▸" : "▾"}</span>` : `<span class="tog"></span>`;
			if (fieldName) html += `<span class="fld">${escapeHtml(fieldName)}</span>`;
			if (hole) html += `<span class="hole" data-edit title="a value still to be written: double click to fill">?</span>`;
			else html += `<span class="chip">${escapeHtml(label(name))}</span>` + (atom ? `<span class="a" data-edit>${escapeHtml(atom)}</span>` : "");
			html += this.problemDot(row) + "</div>";
			if (kids.length || this.hasEmptyPlace(row)) html += `<div class="kids" data-dir="v">${this.treeChildren(row)}</div>`;
			return html + "</div>";
		}

		hasEmptyPlace(row) {
			return this.doc.schema.kinds[this.doc.kind(row)].fields.some((field, index) => field.kind === 2 && !field.optional && !this.doc.children[row].some((kid) => this.doc.field(kid) === index));
		}

		treeChildren(row) {
			const doc = this.doc;
			const fields = doc.schema.kinds[doc.kind(row)].fields;
			const several = fields.filter((field) => field.kind !== 0).length > 1;
			let html = "";
			fields.forEach((field, index) => {
				if (field.kind === 0) return;
				const items = doc.children[row].filter((kid) => doc.field(kid) === index);
				if (field.kind === 1) { for (const kid of items) html += this.treeHtml(kid, field.name); return; }
				if (several && (items.length || !field.optional)) html += `<div class="lh">${escapeHtml(field.name)}</div>`;
				for (const kid of items) html += this.treeHtml(kid, "");
				if (!items.length && !field.optional) html += `<div class="n-empty" data-parent="${doc.uid(row)}" data-field="${index}">empty</div>`;
			});
			return html;
		}

		// ---- blocks ----

		// `plain`: the usual look, without the custom view that would take this node (so a view can put it inside its own)
		blockHtml(row, plain = false) {
			const doc = this.doc;
			if (this.slots && doc.parent(row) === 0) return `<i data-slot="${doc.uid(row)}"></i>`;
			if (!plain && this.useViews) {
				const view = FuncViews.find(doc, row);
				if (view) return view.render(doc, row, this.context);
			}
			const name = doc.kindName(row);
			const fields = doc.schema.kinds[doc.kind(row)].fields;
			if (name === "block") return this.blockStack(row);
			const boxed = name === "file" || (!LINE_KINDS.has(name) && fields.some((field) => VERTICAL.has(field.name)));
			return boxed ? this.boxHtml(row, fields) : this.pillHtml(row, fields);
		}

		pillHtml(row, fields) {
			const doc = this.doc;
			const name = doc.kindName(row), uid = doc.uid(row), cat = category(doc, doc.kind(row));
			const template = TEMPLATES[name];
			let inner;
			if (doc.isHole(row)) inner = `<span class="hole" data-edit title="a value still to be written: double click to fill">?</span>`;
			else if (template !== undefined) inner = (NEEDS_CHIP.has(name) ? `<span class="chip c-${cat}">${escapeHtml(label(name))}</span> ` : "") + this.fill(template, row);
			else {
				const parts = fields.filter((field) => field.kind !== 0).map((field) => this.fieldHtml(row, field.name)).filter(Boolean);
				inner = `<span class="chip c-${cat}">${escapeHtml(label(name))}</span>${this.fieldHtml(row, fields.find((field) => field.kind === 0)?.name)}` + (parts.length ? `(${parts.join(", ")})` : "");
			}
			return `<span class="n pill c-${cat}" data-uid="${uid}">${inner}${this.problemDot(row)}</span>`;
		}

		boxHtml(row, fields) {
			const doc = this.doc;
			const kind = doc.kind(row), name = doc.kindName(row), uid = doc.uid(row), cat = category(doc, kind);
			const collapsed = this.collapsed.has(uid);
			const head = HEADS[name];
			const loose = fields.filter((field) => field.kind !== 0 && !VERTICAL.has(field.name));
			const labelled = loose.length > 1;
			let header = head !== undefined ? this.fill(head, row) : this.fieldHtml(row, fields.find((field) => field.kind === 0)?.name) +
				loose.map((field) => (labelled ? `<span class="fld">${escapeHtml(field.name)}</span>` : "") + this.fieldHtml(row, field.name)).join(" ");
			const bodies = fields.map((field, index) => ({ field, index })).filter(({ field }) => VERTICAL.has(field.name));
			let body = "";
			for (const { field, index } of bodies) body += this.bodyHtml(row, field, index);
			const chip = name === "file" ? "" : `<span class="chip">${escapeHtml(label(name))}</span>`;
			const toggle = body ? `<span class="tog" data-act="toggle">${collapsed ? "▸" : "▾"}</span>` : "";
			return `<div class="n box c-${cat}${collapsed ? " collapsed" : ""}" data-uid="${uid}"><div class="own head">${toggle}${chip}${header}${this.problemDot(row)}</div>` +
				(body ? `<div class="body">${body}</div>` : "") + "</div>";
		}

		bodyHtml(row, field, index) {
			const doc = this.doc;
			const items = doc.children[row].filter((kid) => doc.field(kid) === index);
			if (field.kind === 1) {
				if (!items.length) return "";
				const heading = field.name === "otherwise" && doc.kindName(items[0]) === "block" ? `<div class="bl">else</div>` : "";
				return heading + this.blockHtml(items[0]);
			}
			return this.stackHtml(row, index, items);
		}

		stackHtml(parentRow, index, items) {
			const doc = this.doc;
			const inside = items.length ? items.map((kid) => this.blockHtml(kid)).join("") : `<div class="n-empty" data-parent="${doc.uid(parentRow)}" data-field="${index}">empty</div>`;
			return `<div class="stack" data-dir="v">${inside}</div>`;
		}

		blockStack(row) {
			const doc = this.doc;
			const fields = doc.schema.kinds[doc.kind(row)].fields;
			const items = doc.children[row];
			return `<div class="n blk" data-uid="${doc.uid(row)}">${this.stackHtml(row, 0, items)}</div>`;
		}

		// a template with its fields filled in: `[...]` stays only when everything in it is there
		fill(template, row) {
			const grouped = template.replace(/‹([^‹›]*)›/g, (_, inner) => {
				let missing = false;
				const text = inner.replace(/\{(\w+)\}/g, (_, name) => { const html = this.fieldHtml(row, name); if (html === "") missing = true; return html; });
				return missing ? "" : text;
			});
			return grouped.replace(/\{(\w+)\}/g, (_, name) => this.fieldHtml(row, name));
		}

		fieldHtml(row, name) {
			if (name === undefined) return "";
			const doc = this.doc;
			const fields = doc.schema.kinds[doc.kind(row)].fields;
			const index = fields.findIndex((field) => field.name === name);
			if (index < 0) return "";
			const field = fields[index];
			if (field.kind === 0) {
				const atom = doc.atom(row);
				return atom === "" && doc.kindName(row) !== "str" ? "" : `<span class="a own" data-edit>${escapeHtml(atom)}</span>`;
			}
			const items = doc.children[row].filter((kid) => doc.field(kid) === index);
			if (field.kind === 1) return items.length ? this.blockHtml(items[0]) : "";
			if (!items.length && field.optional) return "";
			if (!items.length) return `<span class="n-empty" data-parent="${doc.uid(row)}" data-field="${index}" data-dir="h">·</span>`;
			return `<span class="il" data-dir="h">${items.map((kid) => this.blockHtml(kid)).join(", ")}</span>`;
		}

		// ---- pointer: select, custom views, drag ----

		viewContext(element) {
			const node = element.closest(".n");
			const uid = node ? Number(node.dataset.uid) : Number(element.dataset.uid);
			return { doc: this.doc, uid, row: this.doc.rowOfUid(uid), apply: (run, coalesce) => this.app.apply(run, coalesce), setAtom: (target, text) => this.doc.setAtom(target, text), esc: escapeHtml };
		}

		viewEvent(type, event) {
			const element = event.target.closest("[data-view]");
			if (!element) return;
			const view = FuncViews.named(element.dataset.view);
			if (view && view.handle && view.handle(type, event, element, this.viewContext(element))) event.preventDefault();
		}

		pointerDown(event) {
			if (event.button !== 0 || event.target.closest("input, select, textarea")) return;
			const toggle = event.target.closest("[data-act=toggle]");
			if (toggle) {
				const uid = Number(toggle.closest(".n").dataset.uid);
				this.collapsed.has(uid) ? this.collapsed.delete(uid) : this.collapsed.add(uid);
				this.render();
				return;
			}
			const viewElement = event.target.closest("[data-view]");
			if (viewElement) {
				const view = FuncViews.named(viewElement.dataset.view);
				if (view && view.handle && view.handle("pointerdown", event, viewElement, this.viewContext(viewElement))) { this.selectElement(viewElement); return; }
			}
			const empty = event.target.closest(".n-empty");
			if (empty && !event.target.closest(".n")?.contains(empty)) return;
			const node = event.target.closest(".n");
			if (!node) return;
			this.host.focus({ preventScroll: true });
			this.selectElement(node);
			this.pressed = { x: event.clientX, y: event.clientY, uid: Number(node.dataset.uid), label: this.labelOf(Number(node.dataset.uid)) };
			const move = (next) => {
				if (!this.pressed) return;
				if (Math.hypot(next.clientX - this.pressed.x, next.clientY - this.pressed.y) < 5) return;
				const pressed = this.pressed;
				this.pressed = null;
				removeEventListener("pointermove", move);
				this.beginDrag({ uid: pressed.uid }, pressed.label, next);
			};
			const up = () => { this.pressed = null; removeEventListener("pointermove", move); removeEventListener("pointerup", up); };
			addEventListener("pointermove", move);
			addEventListener("pointerup", up);
		}

		selectElement(element) {
			const node = element.closest(".n");
			if (node) this.app.select(Number(node.dataset.uid), "tree");
		}

		labelOf(uid) {
			const row = this.doc.rowOfUid(uid);
			if (row < 0) return "";
			const atom = this.doc.atom(row);
			return label(this.doc.kindName(row)) + (atom && atom.length < 18 ? " " + atom : "");
		}

		// ---- dragging a node, or a new one from the palette ----

		// `provider`: another pane that knows where things can be dropped on it (the diagram); by default it is this one
		beginDrag(payload, text, event, provider) {
			this.dragging = { payload, target: null, provider: provider || null };
			document.body.classList.add("dragging");
			this.ghost.textContent = text;
			this.ghost.hidden = false;
			if (payload.uid) this.element(payload.uid)?.classList.add("dragging");
			if (!provider) this.host.querySelectorAll(".n-empty").forEach((empty) => empty.classList.toggle("ok", this.legal(this.doc.rowOfUid(Number(empty.dataset.parent)), Number(empty.dataset.field), payload)));
			const move = (next) => this.dragMove(next);
			const up = (next) => {
				removeEventListener("pointermove", move);
				removeEventListener("pointerup", up);
				removeEventListener("keydown", cancel, true);
				this.endDrag(true);
			};
			const cancel = (key) => {
				if (key.key !== "Escape") return;
				removeEventListener("pointermove", move);
				removeEventListener("pointerup", up);
				removeEventListener("keydown", cancel, true);
				this.endDrag(false);
			};
			addEventListener("pointermove", move);
			addEventListener("pointerup", up);
			addEventListener("keydown", cancel, true);
			this.dragMove(event);
		}

		dragMove(event) {
			if (!this.dragging) return;
			this.ghost.style.left = event.clientX + 12 + "px";
			this.ghost.style.top = event.clientY + 8 + "px";
			const where = this.dragging.provider || this;
			this.dragging.target = where.targetAt(event.clientX, event.clientY, this.dragging.payload);
			where.showTarget(this.dragging.target);
			this.autoScroll(event, where.scroller || this.host);
		}

		autoScroll(event, pane) {
			const box = pane.getBoundingClientRect();
			if (event.clientX < box.left || event.clientX > box.right) return;
			if (event.clientY < box.top + 30) pane.scrollTop -= 14;
			else if (event.clientY > box.bottom - 30) pane.scrollTop += 14;
		}

		endDrag(drop) {
			const dragging = this.dragging;
			this.dragging = null;
			document.body.classList.remove("dragging");
			this.ghost.hidden = true;
			this.dropmark.hidden = true;
			this.host.querySelectorAll(".dragging, .n-empty.ok").forEach((element) => element.classList.remove("dragging", "ok"));
			if (!drop || !dragging || !dragging.target) return;
			const { parentRow, field, index } = dragging.target;
			const parentUid = this.doc.uid(parentRow);
			const payload = dragging.payload;
			if (payload.uid) this.app.apply(() => this.doc.move(payload.uid, parentUid, field, index));
			else this.app.apply(() => this.doc.insert(payload.kind, parentUid, field, index));
		}

		// whether field `field` of the node at `parentRow` takes what is dragged
		legal(parentRow, field, payload) {
			const doc = this.doc;
			if (parentRow < 0 || field < 0) return false;
			const allows = doc.schema.allows[doc.kind(parentRow)][field];
			if (!allows) return false;
			if (payload.uid) {
				const source = doc.rowOfUid(payload.uid);
				return source >= 0 && allows[doc.kind(source)] === 1 && !doc.inside(parentRow, source);
			}
			return allows[payload.kind] === 1;
		}

		// the place a drag at this point would drop: the nearest node under it whose own place takes what is dragged
		targetAt(x, y, payload) {
			const doc = this.doc;
			const under = document.elementFromPoint(x, y);
			if (!under || !this.host.contains(under)) return null;
			for (let element = under.closest(".n, .n-empty"); element; element = element.parentElement?.closest(".n, .n-empty")) {
				if (element.classList.contains("n-empty")) {
					const parentRow = doc.rowOfUid(Number(element.dataset.parent)), field = Number(element.dataset.field);
					if (this.legal(parentRow, field, payload)) return { parentRow, field, index: 0, element, how: "into" };
					continue;
				}
				const row = doc.rowOfUid(Number(element.dataset.uid));
				if (row < 0 || (payload.uid && doc.rowOfUid(payload.uid) === row)) continue;
				const parentRow = doc.parent(row);
				if (parentRow < 0) continue;
				const field = doc.field(row);
				if (!this.legal(parentRow, field, payload)) continue;
				if (doc.schema.kinds[doc.kind(parentRow)].fields[field].kind === 1) return { parentRow, field, index: 0, element, how: "replace" };
				const own = element.querySelector(":scope > .own") || element;
				const rect = own.getBoundingClientRect();
				const horizontal = element.closest("[data-dir]")?.dataset.dir === "h";
				const after = horizontal ? x > rect.left + rect.width / 2 : y > rect.top + rect.height / 2;
				return { parentRow, field, index: doc.item(row) + (after ? 1 : 0), element, how: after ? "after" : "before", horizontal };
			}
			return null;
		}

		showTarget(target) {
			const mark = this.dropmark;
			if (!target) { mark.hidden = true; return; }
			const own = target.whole ? target.element : target.element.querySelector(":scope > .own") || target.element;
			const rect = own.getBoundingClientRect();
			mark.className = "dropmark";
			mark.hidden = false;
			if (target.how === "replace" || target.how === "into") {
				mark.classList.add("box");
				Object.assign(mark.style, { left: rect.left - 2 + "px", top: rect.top - 2 + "px", width: rect.width + 4 + "px", height: rect.height + 4 + "px" });
			} else if (target.horizontal) {
				Object.assign(mark.style, { left: (target.how === "after" ? rect.right : rect.left) - 1 + "px", top: rect.top + "px", width: "3px", height: rect.height + "px" });
			} else {
				Object.assign(mark.style, { left: rect.left + "px", top: (target.how === "after" ? rect.bottom : rect.top) - 1 + "px", width: rect.width + "px", height: "3px" });
			}
		}

		// ---- editing a name or a number in place ----

		doubleClick(event) {
			const editable = event.target.closest("[data-edit]");
			if (!editable) return;
			const node = editable.closest(".n");
			if (!node) return;
			const row = this.doc.rowOfUid(Number(node.dataset.uid));
			if (row < 0) return;
			event.preventDefault();
			this.edit(row, editable);
		}

		edit(row, element) {
			const doc = this.doc;
			if (row < 0) return;
			if (doc.isHole(row)) return this.app.openPrompt(row);
			if (!doc.atom(row) && doc.kindName(row) !== "str") return;
			element = element || this.element(doc.uid(row))?.querySelector("[data-edit]");
			if (!element) return;
			const uid = doc.uid(row);
			const input = document.createElement("input");
			input.className = "edit-in";
			input.value = doc.atom(row);
			input.size = Math.max(4, input.value.length + 1);
			element.replaceChildren(input);
			input.focus();
			input.select();
			let finished = false;
			const finish = (keep) => {
				if (finished) return;
				finished = true;
				if (keep && input.value !== doc.atom(doc.rowOfUid(uid))) this.app.apply(() => doc.setAtom(uid, input.value));
				else this.render();
				this.host.focus({ preventScroll: true });
			};
			input.addEventListener("keydown", (event) => {
				event.stopPropagation();
				if (event.key === "Enter") finish(true);
				else if (event.key === "Escape") finish(false);
			});
			input.addEventListener("blur", () => finish(true));
		}

		// ---- keys ----

		key(event) {
			if (event.target.closest("input")) return;
			const control = event.ctrlKey || event.metaKey;
			const doc = this.doc;
			const row = this.app.selectedRow();
			const key = event.key;
			if (control) {
				if (key.toLowerCase() === "z") { event.preventDefault(); event.shiftKey ? this.app.redo() : this.app.undo(); }
				else if (key.toLowerCase() === "y" || key === "r") { event.preventDefault(); this.app.redo(); }
				return;
			}
			if (event.altKey) return;
			// two-key commands: dd, yy
			const pending = this.pendingKey;
			this.pendingKey = "";
			if (pending && key === pending) {
				event.preventDefault();
				if (key === "d") return this.remove(row);
				if (key === "y") { this.yanked = row >= 0 ? doc.uid(row) : 0; this.app.say(this.yanked ? "copied " + this.labelOf(this.yanked) : ""); return; }
			}
			const handled = this.command(key, row, event);
			if (handled) event.preventDefault();
			else if (key === "d" || key === "y") { this.pendingKey = key; event.preventDefault(); }
		}

		command(key, row, event) {
			const doc = this.doc;
			if (row < 0 && doc.n > 0 && ["j", "k", "h", "l", "ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight"].includes(key)) { this.app.select(doc.uid(0), "tree"); return true; }
			switch (key) {
				case "j": case "ArrowDown": if (row < 0) return true; this.go(this.neighbour(row, 1)); return true;
				case "k": case "ArrowUp": if (row < 0) return true; this.go(this.neighbour(row, -1)); return true;
				case "h": case "ArrowLeft": {
					if (row < 0) return true;
					const uid = doc.uid(row);
					if (this.mode === "tree" && doc.children[row].length && !this.collapsed.has(uid)) { this.collapsed.add(uid); this.render(); } else this.go(doc.parent(row));
					return true;
				}
				case "l": case "ArrowRight": {
					if (row < 0) return true;
					const uid = doc.uid(row);
					if (this.collapsed.has(uid)) { this.collapsed.delete(uid); this.render(); } else if (doc.children[row].length) this.go(doc.children[row][0]);
					return true;
				}
				case " ": { if (row < 0) return true; const uid = doc.uid(row); this.collapsed.has(uid) ? this.collapsed.delete(uid) : this.collapsed.add(uid); this.render(); return true; }
				case "J": return row >= 0 && this.shift(row, 1);
				case "K": return row >= 0 && this.shift(row, -1);
				case ">": return row >= 0 && this.indent(row);
				case "<": return row >= 0 && this.outdent(row);
				case "x": case "Delete": case "Backspace": this.remove(row); return true;
				case "p": if (row >= 0) this.paste(row); return true;
				case "o": case "O": if (row >= 0) this.app.openPrompt(row, key === "o" ? "after" : "before"); return true;
				case "Enter": case "i": case "a": this.edit(row); return true;
				case "u": this.app.undo(); return true;
				case "/": this.app.findPrompt(); return true;
				case "Escape": this.app.select(-1, "tree"); return true;
				case "g": return false;
			}
			return false;
		}

		// the next row on screen: not inside a folded node
		neighbour(row, step) {
			const doc = this.doc;
			for (let at = row + step; at >= 0 && at < doc.n; at += step) {
				let hidden = false;
				for (let up = doc.parent(at); up >= 0; up = doc.parent(up)) if (this.collapsed.has(doc.uid(up))) { hidden = true; break; }
				if (!hidden) return at;
			}
			return row;
		}

		go(row) { if (row >= 0) this.app.select(this.doc.uid(row), "tree"); }

		// move among the items of its own list
		shift(row, step) {
			const doc = this.doc;
			const parent = doc.parent(row);
			if (parent < 0) return true;
			const field = doc.field(row);
			if (doc.schema.kinds[doc.kind(parent)].fields[field].kind !== 2) { this.app.say("only list items move this way"); return true; }
			const siblings = doc.children[parent].filter((kid) => doc.field(kid) === field).length;
			const target = doc.item(row) + step;
			if (target < 0 || target >= siblings) return true;
			this.app.apply(() => doc.move(doc.uid(row), doc.uid(parent), field, step > 0 ? target + 1 : target));
			return true;
		}

		// into the node before it: the first list of its own, or of a block of its, that takes this node
		indent(row) {
			const doc = this.doc;
			const parent = doc.parent(row);
			if (parent < 0 || doc.item(row) === 0) return true;
			const before = doc.children[parent].filter((kid) => doc.field(kid) === doc.field(row))[doc.item(row) - 1];
			const places = [before, ...doc.children[before].filter((kid) => doc.kindName(kid) === "block" || doc.kindName(kid) === "else_if")];
			for (const place of places) {
				const fields = doc.schema.kinds[doc.kind(place)].fields;
				for (let field = 0; field < fields.length; field++) {
					if (fields[field].kind !== 2 || doc.schema.allows[doc.kind(place)][field][doc.kind(row)] !== 1) continue;
					const count = doc.children[place].filter((kid) => doc.field(kid) === field).length;
					this.app.apply(() => doc.move(doc.uid(row), doc.uid(place), field, count));
					return true;
				}
			}
			this.app.say("nothing before it takes it");
			return true;
		}

		// out of its list, to just after the node that holds that list
		outdent(row) {
			const doc = this.doc;
			for (let holder = doc.parent(row); holder >= 0; holder = doc.parent(holder)) {
				const above = doc.parent(holder);
				if (above < 0) break;
				const field = doc.field(holder);
				if (doc.schema.kinds[doc.kind(above)].fields[field].kind !== 2 || doc.schema.allows[doc.kind(above)][field][doc.kind(row)] !== 1) continue;
				this.app.apply(() => doc.move(doc.uid(row), doc.uid(above), field, doc.item(holder) + 1));
				return true;
			}
			this.app.say("already at the outside");
			return true;
		}

		remove(row) {
			const doc = this.doc;
			if (row < 0) return;
			const uid = doc.uid(row), parent = doc.parent(row);
			if (parent < 0) return;
			const parentUid = doc.uid(parent), field = doc.field(row), item = doc.item(row);
			// afterwards: whatever is in its place (a hole, the next item), else the node that held it
			this.app.apply(() => doc.remove(uid), null, () => {
				const parentRow = doc.rowOfUid(parentUid);
				if (parentRow < 0) return -1;
				const kids = doc.children[parentRow].filter((kid) => doc.field(kid) === field);
				return kids.length ? doc.uid(kids[Math.min(item, kids.length - 1)]) : parentUid;
			});
		}

		// a copy of what was yanked, after the selection (or inside it when it is an empty place)
		paste(row) {
			const doc = this.doc;
			const source = doc.rowOfUid(this.yanked);
			if (source < 0 || row < 0) return this.app.say("nothing copied");
			const parent = doc.parent(row);
			if (parent < 0) return;
			const field = doc.field(row);
			if (doc.schema.allows[doc.kind(parent)][field][doc.kind(source)] !== 1 || doc.schema.kinds[doc.kind(parent)].fields[field].kind !== 2) return this.app.say("it does not go there");
			const parentUid = doc.uid(parent), uid = this.yanked, selectedUid = doc.uid(row);
			this.app.apply(() => doc.group(() => {
				let code = doc.duplicate(uid);
				if (code !== 0) return code;
				// the copy is the item after the original
				const original = doc.rowOfUid(uid);
				const copy = doc.children[doc.parent(original)].filter((kid) => doc.field(kid) === doc.field(original))[doc.item(original) + 1];
				code = doc.move(doc.uid(copy), parentUid, field, doc.item(doc.rowOfUid(selectedUid)) + 1);
				return code;
			}));
		}
	}

	root.Structure = Structure;
})(typeof window !== "undefined" ? window : globalThis);
