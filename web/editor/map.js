// The map: the whole tree at once, as nested rectangles. A node's area is the size of the tree below it and its colour is its
// kind, so a long function is a big block, a pile of small statements is a grid, and the red ones have problems. It is redrawn
// on every change (a few thousand rectangles are nothing to a canvas) and it is a way to move: click a rectangle to select it.
(function (root) {
	class MapView {
		constructor(canvas, app) {
			this.canvas = canvas;
			this.app = app;
			this.doc = app.doc;
			this.rects = [];
			this.hover = -1;
			this.queued = false;
			canvas.addEventListener("pointermove", (event) => this.pointer(event, false));
			canvas.addEventListener("pointerleave", () => { this.hover = -1; this.draw(); });
			canvas.addEventListener("pointerdown", (event) => { this.pointer(event, true); canvas.setPointerCapture(event.pointerId); });
			new ResizeObserver(() => this.render()).observe(canvas);
		}

		// draw before the next frame, once, however many changes there were
		render() {
			if (this.queued) return;
			this.queued = true;
			requestAnimationFrame(() => { this.queued = false; this.draw(); });
		}

		draw() {
			const { canvas, doc } = this;
			const ratio = window.devicePixelRatio || 1;
			const width = canvas.clientWidth, height = canvas.clientHeight;
			if (!width || !height) return;
			if (canvas.width !== Math.round(width * ratio) || canvas.height !== Math.round(height * ratio)) {
				canvas.width = Math.round(width * ratio);
				canvas.height = Math.round(height * ratio);
			}
			const context = canvas.getContext("2d");
			context.setTransform(ratio, 0, 0, ratio, 0, 0);
			context.clearRect(0, 0, width, height);
			this.rects = [];
			if (doc.n === 0) return;
			const style = getComputedStyle(document.documentElement);
			const colours = {};
			for (const name of ["decl", "stmt", "expr", "lit", "type", "name", "misc", "line", "accent", "bad", "fg", "bg"]) colours[name] = style.getPropertyValue("--" + name).trim();
			const bad = new Set();
			for (const problem of doc.problems) { const row = doc.nodeAt(problem.start); if (row >= 0 && problem.severity < 2) bad.add(row); }
			this.layout(0, 1, 1, width - 2, height - 2, 0);
			const selected = this.app.selectedRow();
			context.lineWidth = 1;
			for (const rect of this.rects) {
				const cat = FuncViews.category(doc, doc.kind(rect.row));
				context.fillStyle = colours[cat] || colours.misc;
				context.fillRect(rect.x, rect.y, rect.w, rect.h);
				context.strokeStyle = colours.line;
				context.strokeRect(rect.x + 0.5, rect.y + 0.5, rect.w - 1, rect.h - 1);
			}
			context.lineWidth = 2;
			for (const row of bad) {
				const rect = this.rects.find((candidate) => candidate.row === row);
				if (!rect) continue;
				context.strokeStyle = colours.bad;
				context.strokeRect(rect.x + 1, rect.y + 1, rect.w - 2, rect.h - 2);
			}
			for (const [row, colour] of [[this.hover, colours.fg], [selected, colours.accent]]) {
				const rect = row >= 0 ? this.rects.find((candidate) => candidate.row === row) : null;
				if (!rect) continue;
				context.strokeStyle = colour;
				context.strokeRect(rect.x + 1, rect.y + 1, Math.max(rect.w - 2, 1), Math.max(rect.h - 2, 1));
			}
			const note = document.getElementById("show-note");
			if (note) note.textContent = doc.n + " nodes";
		}

		// slice the rectangle along its longer side, a share to each child by the size of what is under it
		layout(row, x, y, width, height, depth) {
			const doc = this.doc;
			this.rects.push({ row, x, y, w: width, h: height });
			const kids = doc.children[row];
			if (!kids.length || width < 7 || height < 7 || depth > 12) return;
			const pad = depth < 2 ? 3 : 1.5;
			const innerX = x + pad, innerY = y + pad, innerWidth = width - 2 * pad, innerHeight = height - 2 * pad;
			let total = 0;
			for (const kid of kids) total += doc.last[kid] - kid + 1;
			const across = innerWidth >= innerHeight;
			let used = 0;
			for (const kid of kids) {
				const share = (doc.last[kid] - kid + 1) / total;
				const length = (across ? innerWidth : innerHeight) * share;
				if (across) this.layout(kid, innerX + used, innerY, length, innerHeight, depth + 1);
				else this.layout(kid, innerX, innerY + used, innerWidth, length, depth + 1);
				used += length;
			}
		}

		pointer(event, click) {
			const box = this.canvas.getBoundingClientRect();
			const x = event.clientX - box.left, y = event.clientY - box.top;
			let found = -1;
			for (let index = this.rects.length - 1; index >= 0; index--) {
				const rect = this.rects[index];
				if (x >= rect.x && x <= rect.x + rect.w && y >= rect.y && y <= rect.y + rect.h) { found = rect.row; break; }
			}
			if (click) { if (found >= 0) this.app.select(this.doc.uid(found), "map"); return; }
			if (found === this.hover) return;
			this.hover = found;
			this.canvas.title = found >= 0 ? FuncViews.label(this.doc.kindName(found)) + " " + this.doc.atom(found) : "";
			this.draw();
		}
	}

	root.MapView = MapView;
})(typeof window !== "undefined" ? window : globalThis);
