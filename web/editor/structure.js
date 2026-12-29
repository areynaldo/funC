// The outline: the program as nodes, one a line, nested. It only shows, with three things you can do: select a node (the text
// jumps to it), fold it, and drag it somewhere else (an edit of the tree, written back into the text). Typing is for the text.
//
// Everything on screen is built as one string and set at once, and every event is handled once on the pane (delegation), so a few
// thousand nodes cost a few milliseconds and no per-node listeners. A node is an element with `data-uid`; a place that takes
// nodes but has none yet is a `.n-empty` with the parent's uid and the field.
(function (root) {
	const escapeHtml = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
	const { label, category } = FuncViews;

	class Structure {
		constructor(host, app) {
			this.host = host;
			this.app = app;
			this.doc = app.doc;
			this.collapsed = new Set();
			this.shell = null; // the html around the declarations, as last drawn
			this.cache = new Map(); // declaration uid: the element built for it, and what it was built from
			this.slots = false;
			this.pressed = null;
			this.dragging = null;
			this.ghost = document.getElementById("ghost");
			this.dropmark = document.getElementById("dropmark");
			this.context = { doc: this.doc, esc: escapeHtml };
			host.addEventListener("pointerdown", (event) => this.pointerDown(event));
			host.addEventListener("keydown", (event) => this.key(event));
		}

		// ---- drawing ----

		render(forget) {
			const doc = this.doc;
			if (doc.n === 0) { this.host.innerHTML = ""; this.cache.clear(); this.shell = null; return; }
			this.bad = new Map();
			for (const problem of doc.problems) {
				const row = doc.nodeAt(problem.start);
				if (row >= 0 && (!this.bad.has(row) || problem.severity < this.bad.get(row).severity)) this.bad.set(row, problem);
			}
			if (forget) { this.cache.clear(); this.shell = null; }
			const scroll = this.host.scrollTop;
			// the file around the declarations is small; each declaration is kept as it was while its text, problems and folds are
			this.slots = true;
			const shell = this.treeHtml(0, "");
			this.slots = false;
			const built = (row) => {
				const holder = document.createElement("template");
				holder.innerHTML = this.treeHtml(row, "");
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

		treeHtml(row, fieldName) {
			const doc = this.doc;
			if (this.slots && doc.parent(row) === 0) return `<i data-slot="${doc.uid(row)}"></i>`;
			const view = FuncViews.find(doc, row);
			if (view) return view.render(doc, row, this.context);
			const kind = doc.kind(row), name = doc.kindName(row), uid = doc.uid(row);
			const kids = doc.children[row];
			const collapsed = this.collapsed.has(uid);
			const atom = doc.atom(row);
			let html = `<div class="n t c-${category(doc, kind)}${collapsed ? " collapsed" : ""}" data-uid="${uid}"><div class="own row">`;
			html += kids.length ? `<span class="tog" data-act="toggle">${collapsed ? "▸" : "▾"}</span>` : `<span class="tog"></span>`;
			if (fieldName) html += `<span class="fld">${escapeHtml(fieldName)}</span>`;
			if (doc.isHole(row)) html += `<span class="hole">?</span>`;
			else html += `<span class="chip">${escapeHtml(label(name))}</span>` + (atom ? `<span class="a">${escapeHtml(atom)}</span>` : "") + this.commentHtml(row) + (collapsed && kids.length ? `<code class="src">${escapeHtml(this.collapsedCode(row))}</code>` : "");
			html += this.problemDot(row) + "</div>";
			if (kids.length || this.hasEmptyPlace(row)) html += `<div class="kids">${this.treeChildren(row)}</div>`;
			return html + "</div>";
		}

		// a folded node shows its code, as written in the syntax in use
		collapsedCode(row) {
			const text = this.doc.text.slice(this.doc.indexOfByte(this.doc.start(row)), this.doc.indexOfByte(this.doc.end(row))).replace(/\s+/g, " ").trim();
			return text.length > 80 ? text.slice(0, 79) + "…" : text;
		}

		// what was written around the node as a comment, as a note on its line
		commentHtml(row) {
			const comments = this.doc.commentsOf(row);
			if (!comments.any) return "";
			const all = [...comments.before, comments.after].filter(Boolean).join(" ");
			return `<span class="cm" title="${escapeHtml(all)}">${escapeHtml(all.length > 60 ? all.slice(0, 59) + "…" : all)}</span>`;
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

		// ---- pointer: select, fold, drag ----

		pointerDown(event) {
			if (event.button !== 0) return;
			const toggle = event.target.closest("[data-act=toggle]");
			if (toggle) {
				const uid = Number(toggle.closest(".n").dataset.uid);
				this.collapsed.has(uid) ? this.collapsed.delete(uid) : this.collapsed.add(uid);
				this.render();
				return;
			}
			const node = event.target.closest(".n");
			if (!node) return;
			this.host.focus({ preventScroll: true });
			const uid = Number(node.dataset.uid);
			this.app.select(uid, "tree");
			this.pressed = { x: event.clientX, y: event.clientY, uid, label: this.labelOf(uid) };
			const move = (next) => {
				if (!this.pressed || Math.hypot(next.clientX - this.pressed.x, next.clientY - this.pressed.y) < 5) return;
				const pressed = this.pressed;
				this.pressed = null;
				removeEventListener("pointermove", move);
				this.beginDrag(pressed.uid, pressed.label, next);
			};
			const up = () => { this.pressed = null; removeEventListener("pointermove", move); removeEventListener("pointerup", up); };
			addEventListener("pointermove", move);
			addEventListener("pointerup", up);
		}

		labelOf(uid) {
			const row = this.doc.rowOfUid(uid);
			if (row < 0) return "";
			const atom = this.doc.atom(row);
			return label(this.doc.kindName(row)) + (atom && atom.length < 18 ? " " + atom : "");
		}

		// ---- dragging a node to another place ----

		beginDrag(uid, text, event) {
			this.dragging = { uid, target: null };
			document.body.classList.add("dragging");
			this.ghost.textContent = text;
			this.ghost.hidden = false;
			this.element(uid)?.classList.add("dragging");
			this.host.querySelectorAll(".n-empty").forEach((empty) => empty.classList.toggle("ok", this.legal(this.doc.rowOfUid(Number(empty.dataset.parent)), Number(empty.dataset.field), uid)));
			const move = (next) => this.dragMove(next);
			const finish = (drop) => {
				removeEventListener("pointermove", move);
				removeEventListener("pointerup", up);
				removeEventListener("keydown", cancel, true);
				this.endDrag(drop);
			};
			const up = () => finish(true);
			const cancel = (key) => { if (key.key === "Escape") finish(false); };
			addEventListener("pointermove", move);
			addEventListener("pointerup", up);
			addEventListener("keydown", cancel, true);
			this.dragMove(event);
		}

		dragMove(event) {
			if (!this.dragging) return;
			this.ghost.style.left = event.clientX + 12 + "px";
			this.ghost.style.top = event.clientY + 8 + "px";
			this.dragging.target = this.targetAt(event.clientX, event.clientY, this.dragging.uid);
			this.showTarget(this.dragging.target);
			const box = this.host.getBoundingClientRect();
			if (event.clientX >= box.left && event.clientX <= box.right) {
				if (event.clientY < box.top + 30) this.host.scrollTop -= 14;
				else if (event.clientY > box.bottom - 30) this.host.scrollTop += 14;
			}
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
			this.app.apply(() => this.doc.move(dragging.uid, this.doc.uid(parentRow), field, index));
		}

		// whether field `field` of the node at `parentRow` takes the node `uid`
		legal(parentRow, field, uid) {
			const doc = this.doc;
			if (parentRow < 0 || field < 0) return false;
			const allows = doc.schema.allows[doc.kind(parentRow)][field];
			const source = doc.rowOfUid(uid);
			return !!allows && source >= 0 && allows[doc.kind(source)] === 1 && !doc.inside(parentRow, source);
		}

		// the place a drag at this point would drop: the nearest node under it whose own place takes what is dragged
		targetAt(x, y, uid) {
			const doc = this.doc;
			const under = document.elementFromPoint(x, y);
			if (!under || !this.host.contains(under)) return null;
			for (let element = under.closest(".n, .n-empty"); element; element = element.parentElement?.closest(".n, .n-empty")) {
				if (element.classList.contains("n-empty")) {
					const parentRow = doc.rowOfUid(Number(element.dataset.parent)), field = Number(element.dataset.field);
					if (this.legal(parentRow, field, uid)) return { parentRow, field, index: 0, element, how: "into" };
					continue;
				}
				const row = doc.rowOfUid(Number(element.dataset.uid));
				if (row < 0 || doc.rowOfUid(uid) === row) continue;
				const parentRow = doc.parent(row);
				if (parentRow < 0) continue;
				const field = doc.field(row);
				if (!this.legal(parentRow, field, uid)) continue;
				if (doc.schema.kinds[doc.kind(parentRow)].fields[field].kind === 1) return { parentRow, field, index: 0, element, how: "replace" };
				const own = element.querySelector(":scope > .own") || element;
				const rect = own.getBoundingClientRect();
				const after = y > rect.top + rect.height / 2;
				return { parentRow, field, index: doc.item(row) + (after ? 1 : 0), element, how: after ? "after" : "before" };
			}
			return null;
		}

		showTarget(target) {
			const mark = this.dropmark;
			if (!target) { mark.hidden = true; return; }
			const own = target.element.querySelector(":scope > .own") || target.element;
			const rect = own.getBoundingClientRect();
			mark.className = "dropmark";
			mark.hidden = false;
			if (target.how === "replace" || target.how === "into") {
				mark.classList.add("box");
				Object.assign(mark.style, { left: rect.left - 2 + "px", top: rect.top - 2 + "px", width: rect.width + 4 + "px", height: rect.height + 4 + "px" });
			} else {
				Object.assign(mark.style, { left: rect.left + "px", top: (target.how === "after" ? rect.bottom : rect.top) - 1 + "px", width: rect.width + "px", height: "3px" });
			}
		}

		// ---- keys: move about, fold ----

		key(event) {
			const control = event.ctrlKey || event.metaKey;
			const row = this.app.selectedRow();
			const key = event.key;
			if (control) {
				if (key.toLowerCase() === "z") { event.preventDefault(); event.shiftKey ? this.app.redo() : this.app.undo(); }
				return;
			}
			if (event.altKey) return;
			const doc = this.doc;
			if (row < 0 && doc.n > 0 && ["j", "k", "h", "l", "ArrowDown", "ArrowUp", "ArrowLeft", "ArrowRight"].includes(key)) { event.preventDefault(); this.app.select(doc.uid(0), "tree"); return; }
			if (row < 0) return;
			const uid = doc.uid(row);
			switch (key) {
				case "j": case "ArrowDown": this.go(this.neighbour(row, 1)); break;
				case "k": case "ArrowUp": this.go(this.neighbour(row, -1)); break;
				case "h": case "ArrowLeft":
					if (doc.children[row].length && !this.collapsed.has(uid)) { this.collapsed.add(uid); this.render(); } else this.go(doc.parent(row));
					break;
				case "l": case "ArrowRight":
					if (this.collapsed.has(uid)) { this.collapsed.delete(uid); this.render(); } else if (doc.children[row].length) this.go(doc.children[row][0]);
					break;
				case " ": this.collapsed.has(uid) ? this.collapsed.delete(uid) : this.collapsed.add(uid); this.render(); break;
				case "Enter": this.app.focusText(); break;
				case "u": this.app.undo(); break;
				default: return;
			}
			event.preventDefault();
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
	}

	root.Structure = Structure;
})(typeof window !== "undefined" ? window : globalThis);
