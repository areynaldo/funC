// The diagram: the program as boxes and arrows, at two levels of abstraction. Reading only: the text is where you write.
//
//   Overview     the declarations as in a UML class diagram: a box for each struct, enum, union, proc and constant, with its fields or
//                its signature in compartments. An arrow from a struct to the type a field holds (solid), from a procedure to the
//                types it takes and the procedures it calls (dashed). Metadata like `#view("table")` shows as a stereotype.
//   Declaration  the tree of one declaration, a box for each node, opened to a readable depth; click a ▸ to open more.
//
// The layout is dagre's (a layered graph layout, about 100 KB) and the pan and zoom is panzoom's (about 30 KB); both are plain files
// next to this one. Everything else is here: one string of HTML for the boxes, one SVG for the arrows.
(function (root) {
	const escapeHtml = (text) => String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
	const { label, category } = FuncViews;
	const CHAR = 7.3, LINE = 17, HEAD = 26, MOST_BOXES = 120;
	const clip = (text, most) => (text.length > most ? text.slice(0, most - 1) + "…" : text);

	class Diagram {
		constructor(host, app) {
			this.host = host;
			this.app = app;
			this.doc = app.doc;
			this.level = "overview";
			this.focus = 0; // the uid of the declaration shown at the level Declaration
			this.collapsed = new Set();
			this.expanded = new Set();
			this.visible = false;
			this.stale = true;
			this.laidOut = "";
			this.size = { width: 0, height: 0 };
			host.innerHTML =
				`<div class="dbar"><span class="seg"><button data-level="overview" title="the declarations and how they refer to each other">Overview</button>` +
				`<button data-level="detail" title="the tree of one declaration">Declaration</button></span><span class="crumbs" data-crumbs></span><span class="grow"></span>` +
				`<button data-zoom="out" title="zoom out">−</button><button data-zoom="in" title="zoom in">+</button><button data-zoom="fit" title="fit everything">fit</button></div>` +
				`<div class="dsurface"><div class="dcanvas"><svg class="dedges"></svg><div class="dnodes"></div></div></div>`;
			this.surface = host.querySelector(".dsurface");
			this.canvas = host.querySelector(".dcanvas");
			this.edges = host.querySelector(".dedges");
			this.nodes = host.querySelector(".dnodes");
			this.canvas.style.transformOrigin = "0 0";
			this.zoom = panzoom(this.canvas, {
				maxZoom: 3, minZoom: 0.05, smoothScroll: false, zoomDoubleClickSpeed: 1,
				beforeMouseDown: (event) => !!event.target.closest(".dn"),
			});
			host.addEventListener("click", (event) => this.click(event));
			host.addEventListener("dblclick", (event) => this.doubleClick(event));
		}

		show(on) {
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

		// ---- the two levels, as a graph: boxes with a size, and arrows between them ----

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
				const lines = this.compartment(target, kind);
				const title = doc.atom(target) || label(kind);
				const stereotype = [kind === "proc" ? "fn" : kind, ...stereotypes].join(", ");
				const width = Math.max(120, ...lines.map((line) => line.length * CHAR + 20), (title.length + 2) * 8.2 + 20, (stereotype.length + 4) * 6.4 + 20);
				const height = HEAD + 14 + (lines.length ? lines.length * LINE + 8 : 0);
				const node = { id: String(doc.uid(item)), uid: doc.uid(item), row: target, kind, w: width, h: height, title, stereotype, lines, cls: "c-" + category(doc, doc.kind(target)) };
				nodes.push(node);
				if (doc.atom(target)) declarations.set(doc.atom(target), node);
			}
			const edges = [], seen = new Set();
			const add = (from, to, text, dashed) => {
				const key = from.id + ">" + to.id + ">" + text;
				if (from === to || seen.has(key)) return;
				seen.add(key);
				edges.push({ from: from.id, to: to.id, label: text, dashed });
			};
			for (const node of nodes) {
				// a type it names is a link; a name of a procedure inside the body is a call
				const walk = (row, inBody, owner) => {
					const kind = doc.kindName(row);
					const own = kind === "param" || kind === "member" ? doc.atom(row) : owner;
					if (kind === "type" && declarations.has(doc.atom(row))) add(node, declarations.get(doc.atom(row)), node.kind === "proc" ? "" : owner, node.kind === "proc");
					else if (kind === "id" && inBody && declarations.get(doc.atom(row))?.kind === "proc") add(node, declarations.get(doc.atom(row)), "calls", true);
					for (const kid of doc.children[row]) walk(kid, inBody || this.fieldName(row, kid) === "body", own);
				};
				for (const kid of doc.children[node.row]) walk(kid, this.fieldName(node.row, kid) === "body", "");
			}
			return { nodes, edges, direction: "TB" };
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

		detailGraph() {
			const doc = this.doc;
			let top = doc.rowOfUid(this.focus);
			if (top < 0) {
				top = doc.children[0][0] ?? -1;
				if (top < 0) return { nodes: [], edges: [], direction: "LR" };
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
				const name = label(doc.kindName(row));
				const shown = doc.isHole(row) ? "?" : clip(doc.atom(row), 18);
				const html = `<div class="dh">${kids.length ? `<span class="tog" data-act="fold">${folded ? "▸" : "▾"}</span>` : ""}<span class="chip">${escapeHtml(name)}</span>` +
					(shown ? `<span class="a">${escapeHtml(shown)}</span>` : "") + (folded ? `<span class="fold">+${doc.last[row] - row}</span>` : "") + `</div>`;
				nodes.push({ id: String(uid), uid, row, w: (kids.length ? 28 : 14) + name.length * 7 + 14 + (shown ? shown.length * CHAR + 8 : 0) + (folded ? 36 : 0), h: HEAD, html, cls: "c-" + category(doc, doc.kind(row)), flat: true });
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
			return { nodes, edges, direction: "LR" };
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
				const inside = node.flat ? node.html : `<div class="dh"><i>«${escapeHtml(node.stereotype)}»</i><b>${escapeHtml(node.title)}</b></div>` +
					(node.lines.length ? `<div class="dc">${node.lines.map((line) => `<div>${escapeHtml(line)}</div>`).join("")}</div>` : "");
				boxes += `<div class="dn ${node.cls}${node.flat ? " flat" : ""}" data-uid="${node.uid}" style="left:${(place.x - node.w / 2).toFixed(1)}px;top:${(place.y - node.h / 2).toFixed(1)}px;width:${node.w}px;height:${node.h}px">${inside}</div>`;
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
			this.edges.setAttribute("width", this.size.width);
			this.edges.setAttribute("height", this.size.height);
			this.edges.innerHTML = paths;
			this.nodes.innerHTML = boxes;
			this.canvas.style.width = this.size.width + "px";
			this.canvas.style.height = this.size.height + "px";
			this.updateBar();
			this.markSelection(this.app.selectedRow());
			// a new picture is fitted; the same picture after an edit stays where the person put it
			const key = this.level + ":" + (this.level === "detail" ? this.focus : "");
			if (key !== this.laidOut) { this.laidOut = key; this.fit(); }
		}

		updateBar() {
			const doc = this.doc;
			for (const button of this.host.querySelectorAll("[data-level]")) button.classList.toggle("on", button.dataset.level === this.level);
			const row = this.level === "detail" ? doc.rowOfUid(this.focus) : -1;
			this.host.querySelector("[data-crumbs]").innerHTML = `<a data-level="overview">${escapeHtml(doc.atom(0) || "file")}</a>` + (row >= 0 ? ` › <b>${escapeHtml(doc.atom(row) || label(doc.kindName(row)))}</b>` : "");
		}

		fit() {
			const { width, height } = this.size;
			const room = { width: this.surface.clientWidth, height: this.surface.clientHeight };
			if (!width || !room.width) return;
			const scale = Math.min(1, room.width / width, room.height / height);
			this.zoom.zoomAbs(0, 0, scale);
			this.zoom.moveTo(Math.max(0, (room.width - width * scale) / 2), Math.max(0, (room.height - height * scale) / 2));
		}

		// ---- selection ----

		// the node selected somewhere else: show it here (at the level Declaration, the declaration it is in)
		onSelect(row) {
			if (!this.visible) return;
			const top = row >= 0 ? this.topOf(row) : -1;
			if (this.level === "detail" && top >= 0 && this.doc.uid(top) !== this.focus) { this.focus = this.doc.uid(top); this.render(); return; }
			this.markSelection(row);
		}

		markSelection(row) {
			this.nodes.querySelectorAll(".dn.sel").forEach((element) => element.classList.remove("sel"));
			if (row < 0) return;
			const top = this.topOf(row);
			const uid = this.level === "overview" ? (top >= 0 ? this.doc.uid(top) : -1) : this.doc.uid(row);
			this.nodes.querySelector(`.dn[data-uid="${uid}"]`)?.classList.add("sel");
		}

		// bring the selected box to the middle if it is out of sight
		reveal() {
			const element = this.nodes.querySelector(".dn.sel");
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
			const zoom = event.target.closest("[data-zoom]");
			if (zoom) {
				const view = this.surface.getBoundingClientRect();
				if (zoom.dataset.zoom === "fit") this.fit();
				else this.zoom.zoomTo(view.left + view.width / 2, view.top + view.height / 2, zoom.dataset.zoom === "in" ? 1.3 : 1 / 1.3);
				return;
			}
			const node = event.target.closest(".dn");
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

		// opening a declaration of the overview shows its tree
		doubleClick(event) {
			const node = event.target.closest(".dn");
			if (!node || this.level !== "overview") return;
			this.app.select(Number(node.dataset.uid), "diagram");
			this.setLevel("detail");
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
