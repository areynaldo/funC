// The diagram: the program as boxes and arrows. Reading only: the text is where you write.
//
//   Overview  the declarations as in a UML class diagram, at three degrees of detail:
//               names        a box for each declaration and the arrows between them
//               signatures   its fields, or its parameters and result
//               statements   a procedure's statements written inside its box, blocks nested
//             Zoom in and the detail follows (Auto), or pick it. Arrows: a struct to the type a field holds (solid), a procedure to the
//             types it takes and the procedures it calls (dashed); each kind can be hidden. Metadata like `#view("table")` shows as a
//             stereotype, comments as notes.
//   AST       the whole tree of one declaration, a box for each node, opened to a readable depth; click a ▸ to open more.
//
// The layout is dagre's (a layered graph layout, about 100 KB) and the pan and zoom is panzoom's (about 30 KB); both are plain files
// next to this one. Everything else is here: one string of HTML for the boxes, one SVG for the arrows.
(function (root) {
	const escapeHtml = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
	const { label, category } = FuncViews;
	const CHAR = 7.3, LINE = 17, HEAD = 26, READABLE = 0.9, MOST_BOXES = 120, MOST_LINES = 8, MOST_COLUMNS = 44, MOST_STATEMENTS = 80;
	const clip = (text, most) => (text.length > most ? text.slice(0, most - 1) + "…" : text);
	const DETAILS = ["names", "signatures", "statements"];

	class Diagram {
		constructor(host, app) {
			this.host = host;
			this.app = app;
			this.doc = app.doc;
			this.level = "overview";
			this.detail = 1;
			this.auto = true; // the detail follows the zoom
			this.show = { calls: true, types: true, notes: true };
			this.focus = 0; // the uid of what the AST shows
			this.collapsed = new Set();
			this.expanded = new Set();
			this.visible = false;
			this.stale = true;
			this.laidOut = "";
			this.size = { width: 0, height: 0 };
			host.innerHTML =
				`<div class="dbar"><span class="seg"><button data-level="overview">Overview</button><button data-level="detail">AST</button></span>` +
				`<span class="seg only-overview">${DETAILS.map((name, index) => `<button data-detail="${index}">${name}</button>`).join("")}<button data-auto>auto</button></span>` +
				`<span class="only-overview toggles">${Object.keys(this.show).map((name) => `<label><input type="checkbox" data-show="${name}" checked>${name}</label>`).join("")}</span>` +
				`<span class="crumbs" data-crumbs></span><span class="grow"></span>` +
				`<button data-zoom="out">−</button><button data-zoom="in">+</button><button data-zoom="fit">fit</button></div>` +
				`<div class="dsurface"><div class="dcanvas"><svg class="dedges"></svg><div class="dnodes"></div></div><div class="dmeasure"></div></div>`;
			this.surface = host.querySelector(".dsurface");
			this.canvas = host.querySelector(".dcanvas");
			this.edges = host.querySelector(".dedges");
			this.nodes = host.querySelector(".dnodes");
			this.measure = host.querySelector(".dmeasure");
			this.canvas.style.transformOrigin = "0 0";
			this.zoom = panzoom(this.canvas, {
				maxZoom: 3, minZoom: 0.05, smoothScroll: false, zoomDoubleClickSpeed: 1,
				beforeMouseDown: (event) => !!event.target.closest(".dn, .sn"),
			});
			this.zoom.on("zoom", () => this.zoomed());
			host.addEventListener("click", (event) => this.click(event));
			host.addEventListener("change", (event) => this.change(event));
			host.addEventListener("dblclick", (event) => this.doubleClick(event));
		}

		setVisible(on) {
			this.visible = on;
			if (on && this.stale) this.render();
		}

		// ---- reading the tree ----

		fieldName(row, kid) { return this.doc.schema.kinds[this.doc.kind(row)].fields[this.doc.field(kid)].name; }
		items(row, name) { return this.doc.children[row].filter((kid) => this.fieldName(row, kid) === name); }
		child(row, name) { return this.items(row, name)[0] ?? -1; }
		source(row) { return this.doc.text.slice(this.doc.indexOfByte(this.doc.start(row)), this.doc.indexOfByte(this.doc.end(row))); }

		// the top-level item that holds this node
		topOf(row) {
			const doc = this.doc;
			while (row > 0 && doc.parent(row) > 0) row = doc.parent(row);
			return row > 0 ? row : -1;
		}

		// ---- the overview, as a graph: boxes with a size, and arrows between them ----

		overviewGraph() {
			const doc = this.doc;
			const declarations = new Map(); // name: its box, for the structs, enums, unions and procedures that can be pointed at
			const nodes = [];
			for (const item of doc.children[0]) {
				let target = item;
				const stereotypes = [];
				while (doc.kindName(target) === "directive") {
					const arguments_ = this.items(target, "arguments").map((kid) => doc.atom(kid));
					stereotypes.push(doc.atom(target) === "view" ? "view: " + (arguments_[0] || "") : doc.atom(target));
					target = this.child(target, "target");
					if (target < 0) break;
				}
				if (target < 0 || doc.kindName(target) === "import" || doc.kindName(target) === "directive") continue;
				const kind = doc.kindName(target);
				const title = doc.atom(target) || label(kind);
				const stereotype = [kind === "proc" ? "fn" : kind, ...stereotypes].join(", ");
				const lines = this.detail >= 1 ? this.compartment(target, kind) : [];
				const comments = this.show.notes ? doc.commentsOf(item) : { before: [], after: "" };
				const note = clip([...comments.before, comments.after].filter(Boolean).join(" "), 44);
				const body = this.detail >= 2 && kind === "proc" ? this.bodyHtml(target) : "";
				const node = { id: String(doc.uid(item)), uid: doc.uid(item), row: target, kind, title, stereotype, lines, note, body, cls: "c-" + category(doc, doc.kind(target)) };
				this.size_(node);
				nodes.push(node);
				if (doc.atom(target)) declarations.set(doc.atom(target), node);
			}
			const edges = [], seen = new Set();
			const add = (from, to, text, calls) => {
				if (calls ? !this.show.calls : !this.show.types) return;
				const key = from.id + ">" + to.id + ">" + text;
				if (from === to || seen.has(key)) return;
				seen.add(key);
				edges.push({ from: from.id, to: to.id, label: text, dashed: calls || from.kind === "proc" });
			};
			for (const node of nodes) {
				// a type it names is a link; a name of a procedure inside the body is a call
				const walk = (row, inBody, owner) => {
					const kind = doc.kindName(row);
					const own = kind === "param" || kind === "member" ? doc.atom(row) : owner;
					if (kind === "type" && declarations.has(doc.atom(row))) add(node, declarations.get(doc.atom(row)), node.kind === "proc" ? "" : owner, false);
					else if (kind === "id" && inBody && declarations.get(doc.atom(row))?.kind === "proc") add(node, declarations.get(doc.atom(row)), "calls", true);
					for (const kid of doc.children[row]) walk(kid, inBody || this.fieldName(row, kid) === "body", own);
				};
				for (const kid of doc.children[node.row]) walk(kid, this.fieldName(node.row, kid) === "body", "");
			}
			return { nodes, edges, direction: "TB" };
		}

		// the html inside a box, and the size it needs: measured when it holds statements, counted otherwise
		boxHtml(node) {
			return `<div class="dh"><i>«${escapeHtml(node.stereotype)}»</i><b>${escapeHtml(node.title)}</b></div>` + (node.note ? `<div class="cm">${escapeHtml(node.note)}</div>` : "") +
				(node.lines.length ? `<div class="dc">${node.lines.map((line) => `<div>${escapeHtml(line)}</div>`).join("")}</div>` : "") +
				(node.body ? `<div class="dc flow">${node.body}</div>` : "");
		}

		size_(node) {
			if (node.body) {
				this.measure.innerHTML = `<div class="dn ${node.cls}" style="position:static;width:max-content">${this.boxHtml(node)}</div>`;
				const box = this.measure.firstElementChild;
				node.w = Math.ceil(box.offsetWidth) + 2;
				node.h = Math.ceil(box.offsetHeight) + 2;
				this.measure.innerHTML = "";
				return;
			}
			node.w = Math.max(this.detail === 0 ? 80 : 120, ...node.lines.map((line) => line.length * CHAR + 20), (node.title.length + 2) * 8.2 + 20, (node.stereotype.length + 4) * 6.4 + 20, node.note.length * 6 + 20);
			node.h = HEAD + 14 + (node.lines.length ? node.lines.length * LINE + 8 : 0) + (node.note ? 18 : 0);
		}

		// the lines under the name of a declaration
		compartment(row, kind) {
			const typeOf = (member) => { const type = this.child(member, "type"); return type < 0 ? "" : this.source(type); };
			const named = (member) => this.doc.atom(member) + (typeOf(member) ? ": " + typeOf(member) : "");
			if (kind === "proc") {
				const lines = this.items(row, "parameters").map(named);
				const result = this.child(row, "result");
				if (result >= 0) lines.push("→ " + this.source(result));
				return lines.map((line) => clip(line, 40));
			}
			if (kind === "const") {
				const value = this.child(row, "value");
				return value < 0 ? [] : [clip("= " + this.source(value).replace(/\s+/g, " "), 40)];
			}
			return this.doc.children[row].filter((kid) => ["param", "member", "field"].includes(this.doc.kindName(kid))).map((kid) => clip(named(kid), 40));
		}

		// the statements of a procedure, inline: a box for each with its code, blocks nested, an arrow down between neighbours
		bodyHtml(proc) {
			const body = this.child(proc, "body");
			if (body < 0) return "";
			let count = 0;
			const flow = (row) => {
				const doc = this.doc;
				if (++count > MOST_STATEMENTS) return count === MOST_STATEMENTS + 1 ? `<div class="sl">…</div>` : "";
				const nested = doc.children[row].filter((kid) => ["block", "else_if", "case"].includes(doc.kindName(kid)) || doc.schema.statement[doc.kind(kid)]);
				let text = this.source(row);
				if (nested.length) text = text.slice(0, Math.max(0, doc.indexOfByte(doc.start(nested[0])) - doc.indexOfByte(doc.start(row))));
				text = clip(text.replace(/\s+/g, " ").replace(/\s*[{:]$/, "").trim(), 90);
				let inside = "";
				for (const kid of nested) {
					if (doc.kindName(kid) === "block") {
						if (this.fieldName(row, kid) === "otherwise") inside += `<div class="sl">else</div>`;
						inside += doc.children[kid].map(flow).join("");
					} else inside += flow(kid);
				}
				const comments = this.show.notes ? doc.commentsOf(row) : { before: [], after: "" };
				const note = comments.before.length ? `<div class="cm">${comments.before.map(escapeHtml).join("<br>")}</div>` : "";
				return `<div class="sn c-${category(doc, doc.kind(row))}" data-uid="${doc.uid(row)}">${note}<div class="sh"><span class="chip">${escapeHtml(label(doc.kindName(row)))}</span><code>${escapeHtml(text)}</code>` +
					`${comments.after ? `<span class="cm">${escapeHtml(comments.after)}</span>` : ""}</div>${inside ? `<div class="sb">${inside}</div>` : ""}</div>`;
			};
			return this.doc.children[body].map(flow).join("");
		}

		// ---- the AST of one declaration or statement ----

		detailGraph() {
			const doc = this.doc;
			let top = doc.rowOfUid(this.focus);
			if (top < 0) {
				top = doc.children[0][0] ?? -1;
				if (top < 0) return { nodes: [], edges: [], direction: "TB" };
				this.focus = doc.uid(top);
			}
			// how deep to open: as deep as keeps the boxes few enough to read
			const counts = [];
			const count = (row, depth) => { counts[depth] = (counts[depth] || 0) + 1; for (const kid of doc.children[row]) count(kid, depth + 1); };
			count(top, 0);
			let limit = 1, total = counts[0];
			while (limit < counts.length && total + counts[limit] <= MOST_BOXES) total += counts[limit++];
			const nodes = [], edges = [];
			const walk = (row, depth) => {
				const uid = doc.uid(row), kids = doc.children[row];
				const folded = kids.length > 0 && (this.collapsed.has(uid) || (depth >= limit && !this.expanded.has(uid)));
				// folded: what is under it, as it is written in the syntax in use, with its own lines
				let lines = [];
				if (folded) {
					lines = this.source(row).replace(/\t/g, "    ").split("\n").map((line) => line.replace(/\s+$/, ""));
					const indents = lines.slice(1).filter((line) => line.trim()).map((line) => line.length - line.trimStart().length);
					const strip = indents.length ? Math.min(...indents) : 0;
					lines = lines.map((line, index) => (index === 0 ? line.trim() : line.slice(strip))).filter((line, index) => index === 0 || line.trim());
					if (lines.length > MOST_LINES) lines = [...lines.slice(0, MOST_LINES - 1), "…"];
					lines = lines.map((line) => clip(line, MOST_COLUMNS));
				}
				const shown = doc.isHole(row) ? "?" : clip(doc.atom(row), 18);
				const name = label(doc.kindName(row));
				const html = `<div class="dh">${kids.length ? `<span class="tog" data-act="fold">${folded ? "▸" : "▾"}</span>` : ""}<span class="chip">${escapeHtml(name)}</span>` +
					(shown ? `<span class="a">${escapeHtml(shown)}</span>` : "") + `</div>` + (lines.length ? `<pre class="src">${escapeHtml(lines.join("\n"))}</pre>` : "");
				const note = doc.commentsOf(row), tip = [...note.before, note.after].filter(Boolean).join(" ");
				const head = (kids.length ? 28 : 14) + name.length * 7 + 14 + (shown ? shown.length * CHAR + 8 : 0);
				const widest = lines.reduce((most, line) => Math.max(most, line.length), 0);
				nodes.push({ id: String(uid), uid, row, tip, w: Math.max(head, widest * 7.3 + 20), h: HEAD + (lines.length ? lines.length * 15 + 10 : 0), html, cls: "c-" + category(doc, doc.kind(row)) + (lines.length ? " tall" : ""), flat: true });
				if (folded) return;
				let previous = -1;
				for (const kid of kids) {
					const at = doc.field(kid);
					edges.push({ from: String(uid), to: String(doc.uid(kid)), label: at !== previous ? this.fieldName(row, kid) : "", dashed: false });
					previous = at;
					walk(kid, depth + 1);
				}
			};
			walk(top, 0);
			return { nodes, edges, direction: "TB" };
		}

		// ---- drawing ----

		render() {
			if (!this.visible || this.doc.n === 0) { this.stale = true; return; }
			this.stale = false;
			const graph = this.level === "overview" ? this.overviewGraph() : this.detailGraph();
			const layout = new dagre.graphlib.Graph({ multigraph: true });
			const down = graph.direction === "TB";
			layout.setGraph({ rankdir: graph.direction, nodesep: down ? 36 : 10, ranksep: down ? 54 : 60, marginx: 20, marginy: 20 });
			layout.setDefaultEdgeLabel(() => ({}));
			for (const node of graph.nodes) layout.setNode(node.id, { width: node.w, height: node.h });
			graph.edges.forEach((edge, index) => { edge.name = "e" + index; layout.setEdge(edge.from, edge.to, { label: edge.label, dashed: edge.dashed }, edge.name); });
			dagre.layout(layout);

			let boxes = "";
			for (const node of graph.nodes) {
				const place = layout.node(node.id);
				const inside = node.flat ? node.html : this.boxHtml(node);
				boxes += `<div class="dn ${node.cls}${node.flat ? " flat" : ""}"${node.tip ? ` title="${escapeHtml(node.tip)}"` : ""} data-uid="${node.uid}" style="left:${(place.x - node.w / 2).toFixed(1)}px;top:${(place.y - node.h / 2).toFixed(1)}px;width:${node.w}px;height:${node.h}px">${inside}</div>`;
			}
			let paths = `<defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="8" markerHeight="8" orient="auto-start-reverse"><path d="M1 1 L9 5 L1 9" fill="none" stroke="currentColor" stroke-width="1.4"/></marker></defs>`;
			for (const edge of graph.edges) {
				const points = layout.edge(edge.from, edge.to, edge.name).points;
				const d = points.map((point, index) => (index === 0 ? "M" : "L") + point.x.toFixed(1) + " " + point.y.toFixed(1)).join(" ");
				paths += `<path d="${d}" marker-end="url(#arrow)"${edge.dashed ? ` stroke-dasharray="5 4"` : ""}/>`;
				if (edge.label) {
					const middle = points[Math.floor(points.length / 2)];
					paths += `<text x="${(middle.x + 4).toFixed(1)}" y="${(middle.y - 3).toFixed(1)}">${escapeHtml(edge.label)}</text>`;
				}
			}
			const size = layout.graph();
			this.size = { width: size.width || 0, height: size.height || 0 };
			const first = graph.nodes[0];
			this.rootX = this.level === "detail" && first ? layout.node(first.id).x : null; // the AST is opened on its root
			this.edges.setAttribute("width", this.size.width);
			this.edges.setAttribute("height", this.size.height);
			this.edges.innerHTML = paths;
			this.nodes.innerHTML = boxes;
			this.canvas.style.width = this.size.width + "px";
			this.canvas.style.height = this.size.height + "px";
			this.updateBar();
			this.markSelection(this.app.selectedRow());
			// a new picture is fitted; the same picture after an edit or a change of detail stays where the person put it
			const key = this.level + ":" + (this.level === "detail" ? this.focus : "");
			if (key !== this.laidOut) { this.laidOut = key; this.fit(); }
		}

		updateBar() {
			const doc = this.doc;
			this.host.querySelector(".dbar").dataset.mode = this.level;
			for (const button of this.host.querySelectorAll("[data-level]")) button.classList.toggle("on", button.dataset.level === this.level);
			for (const button of this.host.querySelectorAll("[data-detail]")) button.classList.toggle("on", !this.auto && Number(button.dataset.detail) === this.detail);
			this.host.querySelector("[data-auto]").classList.toggle("on", this.auto);
			const row = this.level === "detail" ? doc.rowOfUid(this.focus) : -1;
			this.host.querySelector("[data-crumbs]").innerHTML = row >= 0 ? `<a data-level="overview">${escapeHtml(doc.atom(0) || "file")}</a> › <b>${escapeHtml(doc.atom(row) || label(doc.kindName(row)))}</b>` : (this.auto ? DETAILS[this.detail] : "");
		}

		fit() {
			const { width, height } = this.size;
			const room = { width: this.surface.clientWidth, height: this.surface.clientHeight };
			if (!width || !room.width) return;
			// never smaller than readable: a big picture is centred and panned, not shrunk to dust
			const scale = Math.max(READABLE, Math.min(1, room.width / width, room.height / height));
			this.zoom.zoomAbs(0, 0, scale);
			this.zoom.moveTo(this.rootX !== null && width * scale > room.width ? room.width / 2 - this.rootX * scale : (room.width - width * scale) / 2, Math.max(0, (room.height - height * scale) / 2));
		}

		// ---- the detail follows the zoom ----

		zoomed() {
			if (!this.auto || this.level !== "overview") return;
			clearTimeout(this.zoomTimer);
			this.zoomTimer = setTimeout(() => {
				const scale = this.zoom.getTransform().scale;
				const wanted = scale < 0.6 ? 0 : scale < 1.1 ? 1 : 2;
				if (wanted !== this.detail) this.setDetail(wanted);
			}, 180);
		}

		// draw again with another detail, keeping the box nearest the middle of the view where it was
		setDetail(detail) {
			this.detail = detail;
			const view = this.surface.getBoundingClientRect();
			const centre = { x: view.left + view.width / 2, y: view.top + view.height / 2 };
			let best = null, away = Infinity;
			for (const element of this.nodes.querySelectorAll(".dn")) {
				const box = element.getBoundingClientRect();
				const distance = Math.hypot(box.left + box.width / 2 - centre.x, box.top + box.height / 2 - centre.y);
				if (distance < away) { away = distance; best = { uid: element.dataset.uid, x: box.left + box.width / 2 - centre.x, y: box.top + box.height / 2 - centre.y }; }
			}
			this.render();
			const element = best && this.nodes.querySelector(`.dn[data-uid="${best.uid}"]`);
			if (!element) return;
			const box = element.getBoundingClientRect();
			const transform = this.zoom.getTransform();
			this.zoom.moveTo(transform.x - (box.left + box.width / 2 - centre.x - best.x), transform.y - (box.top + box.height / 2 - centre.y - best.y));
		}

		// ---- selection ----

		// the node selected somewhere else: show it here (in the AST, the declaration it is in)
		onSelect(row) {
			if (!this.visible) return;
			const top = row >= 0 ? this.topOf(row) : -1;
			if (this.level === "detail" && top >= 0 && !this.within(row, this.doc.rowOfUid(this.focus))) { this.focus = this.doc.uid(top); this.render(); return; }
			this.markSelection(row);
		}

		// whether a node is the other or inside it
		within(row, ancestor) {
			return ancestor >= 0 && (row === ancestor || this.doc.inside(row, ancestor));
		}

		// the box of the node, or of the nearest one around it that has a box
		markSelection(row) {
			this.nodes.querySelectorAll(".sel").forEach((element) => element.classList.remove("sel"));
			for (let at = row; at >= 0; at = this.doc.parent(at)) {
				const element = this.nodes.querySelector(`[data-uid="${this.doc.uid(at)}"]`);
				if (element) { element.classList.add("sel"); return; }
			}
		}

		// bring the selected box to the middle if it is out of sight
		reveal() {
			const element = this.nodes.querySelector(".sel");
			if (!element || !this.visible) return;
			const box = element.getBoundingClientRect(), view = this.surface.getBoundingClientRect();
			if (box.left >= view.left && box.right <= view.right && box.top >= view.top && box.bottom <= view.bottom) return;
			const transform = this.zoom.getTransform();
			this.zoom.moveTo(transform.x + (view.left + view.width / 2) - (box.left + box.width / 2), transform.y + (view.top + view.height / 2) - (box.top + box.height / 2));
		}

		// ---- events ----

		click(event) {
			const level = event.target.closest("[data-level]");
			if (level) return this.setLevel(level.dataset.level);
			const detail = event.target.closest("[data-detail]");
			if (detail) { this.auto = false; this.setDetail(Number(detail.dataset.detail)); return; }
			if (event.target.closest("[data-auto]")) { this.auto = !this.auto; this.updateBar(); this.zoomed(); return; }
			const zoom = event.target.closest("[data-zoom]");
			if (zoom) {
				const view = this.surface.getBoundingClientRect();
				if (zoom.dataset.zoom === "fit") this.fit();
				else this.zoom.zoomTo(view.left + view.width / 2, view.top + view.height / 2, zoom.dataset.zoom === "in" ? 1.3 : 1 / 1.3);
				return;
			}
			const node = event.target.closest(".dn, .sn");
			if (!node) return;
			const uid = Number(node.dataset.uid);
			const fold = event.target.closest("[data-act=fold]");
			if (fold) {
				if (fold.textContent === "▾") { this.expanded.delete(uid); this.collapsed.add(uid); } else { this.collapsed.delete(uid); this.expanded.add(uid); }
				this.render();
				return;
			}
			this.app.select(uid, "diagram");
		}

		change(event) {
			const toggle = event.target.closest("[data-show]");
			if (!toggle) return;
			this.show[toggle.dataset.show] = toggle.checked;
			this.setDetail(this.detail);
		}

		// opening a box shows its tree
		doubleClick(event) {
			const node = event.target.closest(".dn, .sn");
			if (!node || this.level === "detail") return;
			const uid = Number(node.dataset.uid);
			this.app.select(uid, "diagram");
			this.focus = uid;
			this.level = "detail";
			this.render();
		}

		setLevel(level) {
			if (level === "detail") {
				const row = this.app.selectedRow();
				const top = row >= 0 ? this.topOf(row) : -1;
				if (top >= 0) this.focus = this.doc.uid(top);
			}
			this.level = level;
			this.render();
		}
	}

	root.Diagram = Diagram;
})(typeof window !== "undefined" ? window : globalThis);
