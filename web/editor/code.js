// The text pane: a real <textarea> (so selection, IME, clipboard and accessibility are the browser's) with a highlighted copy
// of the same text behind it. The copy is coloured from the tokens the parser recorded, so every syntax is highlighted
// with no grammar of its own here, and it carries marks: the selected node, problems, the vim cursor.
(function (root) {
	const escapeHtml = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

	class CodePane {
		constructor(host, app) {
			this.host = host;
			this.app = app;
			this.doc = app.doc;
			this.vimOn = false;
			this.vimMode = "insert";
			this.visual = null;
			host.innerHTML = `<div class="code-scroll"><div class="code-size"><pre class="code-gutter" aria-hidden="true"></pre>` +
				`<div class="code-body"><pre class="code-hl" aria-hidden="true"></pre>` +
				`<textarea class="code-in" spellcheck="false" autocapitalize="off" autocomplete="off" wrap="off" aria-label="program text"></textarea></div></div></div>`;
			this.scroller = host.querySelector(".code-scroll");
			this.gutter = host.querySelector(".code-gutter");
			this.highlight = host.querySelector(".code-hl");
			this.input = host.querySelector(".code-in");
			this.gutterLines = 0;
			this.drawn = [];
			this.lineHeight = 20;
			this.characterWidth = this.measure();
			this.vim = new FuncVim.Vim(this.vimHost());
			this.input.addEventListener("input", () => this.typed());
			this.input.addEventListener("keydown", (event) => this.key(event));
			this.input.addEventListener("keyup", () => this.caretMoved());
			this.input.addEventListener("pointerup", () => this.caretMoved());
			this.input.addEventListener("focus", () => app.focus("code"));
			this.input.addEventListener("scroll", () => this.input.scrollTo(0, 0));
		}

		measure() {
			const probe = document.createElement("span");
			probe.style.cssText = "font:13px ui-monospace,'Cascadia Code','SF Mono',Menlo,Consolas,monospace;position:absolute;visibility:hidden;white-space:pre";
			probe.textContent = "x".repeat(100);
			document.body.appendChild(probe);
			const width = probe.getBoundingClientRect().width / 100;
			probe.remove();
			return width || 7.8;
		}

		get text() { return this.input.value; }

		// ---- what the person types ----

		typed() {
			this.app.textChanged(this.input.value, "typing");
		}

		key(event) {
			const control = event.ctrlKey || event.metaKey;
			if (control && event.key.toLowerCase() === "z") { event.preventDefault(); event.shiftKey ? this.app.redo() : this.app.undo(); return; }
			if (control && event.key.toLowerCase() === "y") { event.preventDefault(); this.app.redo(); return; }
			if (this.vimOn && this.vim.handle(event)) { event.preventDefault(); return; }
			if (event.key === "Tab" && !control && !event.altKey) {
				event.preventDefault();
				this.insert("\t");
			} else if (event.key === "Enter" && !control && !event.shiftKey) {
				event.preventDefault();
				const text = this.input.value, at = this.input.selectionStart;
				const lineStart = text.lastIndexOf("\n", at - 1) + 1;
				const indent = text.slice(lineStart, at).match(/^[ \t]*/)[0];
				const opens = /[{(\[:]$/.test(text.slice(lineStart, at).trimEnd()) ? "\t" : "";
				this.insert("\n" + indent + opens);
			}
		}

		// type text at the caret as the browser would, so the input event and the browser's own bookkeeping still happen
		insert(text) {
			const input = this.input;
			input.setRangeText(text, input.selectionStart, input.selectionEnd, "end");
			this.typed();
		}

		caretMoved() {
			this.app.selectFromCaret();
			this.render();
		}

		// ---- drawing ----

		// The highlighted copy, a line at a time: each line is built from the tokens of the parse and the marks, and only a line whose
		// html changed is touched in the page, so a keystroke or a new selection costs the lines it changed, not the whole file
		render() {
			const doc = this.doc;
			const text = this.input.value;
			const current = text === doc.text;
			const marks = this.marks(text, current);
			const tokens = current ? this.tokenRanges() : { starts: [], ends: [], kinds: [] };
			const lines = text.split("\n");
			const html = new Array(lines.length);
			let offset = 0, token = 0;
			for (let line = 0; line < lines.length; line++) {
				const from = offset, to = offset + lines[line].length;
				while (token < tokens.ends.length && tokens.ends[token] <= from) token++;
				html[line] = this.lineHtml(text, from, to, tokens, token, marks) + "\n";
				offset = to + 1;
			}
			const parent = this.highlight;
			if (parent.childElementCount !== lines.length) {
				parent.innerHTML = html.map((one) => `<span>${one}</span>`).join("");
			} else {
				const elements = parent.children;
				for (let line = 0; line < lines.length; line++) if (this.drawn[line] !== html[line]) elements[line].innerHTML = html[line];
			}
			this.drawn = html;
			this.numbers(text);
		}

		// the tokens as character ranges: the module counts bytes, the page counts UTF-16 units (kept until the document changes)
		tokenRanges() {
			const doc = this.doc;
			if (this.ranges && this.ranges.version === doc.version) return this.ranges;
			const starts = [], ends = [], kinds = [];
			const tokens = doc.tokens, length = doc.text.length;
			for (let at = 0; at < tokens.length; at += 5) {
				const from = doc.indexOfByte(tokens[at]), to = doc.indexOfByte(tokens[at] + tokens[at + 1]);
				if (to <= from || to > length) continue;
				starts.push(from); ends.push(to); kinds.push(tokens[at + 2]);
			}
			this.ranges = { version: doc.version, starts, ends, kinds };
			return this.ranges;
		}

		// one line, [from, to) of the text: pieces with the same token and the same marks, each in a span of its classes
		lineHtml(text, from, to, tokens, first, marks) {
			const here = marks.filter((mark) => mark.to >= from && mark.from <= to);
			if (first >= tokens.starts.length || tokens.starts[first] >= to) {
				if (!here.length) return escapeHtml(text.slice(from, to));
			}
			const bounds = new Set([from, to]);
			for (let token = first; token < tokens.starts.length && tokens.starts[token] < to; token++) {
				bounds.add(Math.max(tokens.starts[token], from));
				bounds.add(Math.min(tokens.ends[token], to));
			}
			for (const mark of here) { bounds.add(Math.max(mark.from, from)); bounds.add(Math.min(mark.to, to)); }
			const sorted = Array.from(bounds).sort((a, b) => a - b);
			let html = "", token = first;
			for (let index = 0; index < sorted.length; index++) {
				const start = sorted[index];
				for (const mark of here) if (mark.from === mark.to && mark.from === start) html += `<span class="${mark.cls}"></span>`;
				const end = sorted[index + 1];
				if (end === undefined || end <= start) continue;
				while (token < tokens.ends.length && tokens.ends[token] <= start) token++;
				let classes = token < tokens.starts.length && tokens.starts[token] <= start ? "t" + tokens.kinds[token] : "";
				for (const mark of here) if (mark.from < mark.to && mark.from <= start && end <= mark.to) classes += " " + mark.cls;
				const piece = escapeHtml(text.slice(start, end));
				html += classes ? `<span class="${classes}">${piece}</span>` : piece;
			}
			return html;
		}

		numbers(text) {
			let count = 1;
			for (let index = text.indexOf("\n"); index >= 0; index = text.indexOf("\n", index + 1)) count++;
			if (count === this.gutterLines) return;
			this.gutterLines = count;
			let numbers = "";
			for (let line = 1; line <= count; line++) numbers += line + "\n";
			this.gutter.textContent = numbers;
			this.gutter.style.minWidth = String(count).length + 3 + "ch";
		}

		marks(text, current) {
			const doc = this.doc;
			const marks = [];
			const row = this.app.selectedRow();
			if (current && row >= 0) {
				const from = doc.indexOfByte(doc.start(row)), to = doc.indexOfByte(doc.end(row));
				if (to > from) marks.push({ from, to, cls: "m-sel" });
			}
			if (current) for (const problem of doc.problems) {
				const from = doc.indexOfByte(problem.start);
				const to = Math.max(doc.indexOfByte(problem.end), from + 1);
				marks.push({ from: Math.min(from, text.length), to: Math.min(to, text.length), cls: problem.severity === 2 ? "m-warn" : "m-err" });
			}
			if (this.visual) marks.push({ from: this.visual.from, to: this.visual.to, cls: "m-visual" });
			if (this.vimOn && this.vimMode !== "insert") {
				const at = this.input.selectionStart;
				marks.push(at < text.length && text[at] !== "\n" ? { from: at, to: at + 1, cls: "m-cur" } : { from: at, to: at, cls: "m-cur0" });
			}
			return marks.filter((mark) => mark.from <= mark.to);
		}

		// ---- from outside ----

		// the document changed some other way (an edit of the tree, undo, another syntax): show its text
		sync(focusNode) {
			const doc = this.doc;
			if (this.input.value !== doc.text) {
				const caret = this.input.selectionStart;
				this.input.value = doc.text;
				this.input.setSelectionRange(Math.min(caret, doc.text.length), Math.min(caret, doc.text.length));
			}
			this.render();
		}

		// scroll the node's text into view; the caret goes there too when this pane is the one being used
		reveal(row, moveCaret) {
			const doc = this.doc;
			if (row < 0 || this.input.value !== doc.text) return;
			const index = doc.indexOfByte(doc.start(row));
			if (moveCaret) this.input.setSelectionRange(index, index);
			this.scrollTo(index);
		}

		scrollTo(index) {
			const before = this.input.value.slice(0, index);
			const line = before.split("\n").length - 1;
			const column = index - (before.lastIndexOf("\n") + 1);
			const top = 10 + line * this.lineHeight, bottom = top + this.lineHeight;
			const view = this.scroller;
			if (top < view.scrollTop + 10) view.scrollTop = Math.max(0, top - view.clientHeight / 3);
			else if (bottom > view.scrollTop + view.clientHeight - 30) view.scrollTop = bottom - view.clientHeight * 2 / 3;
			const left = column * this.characterWidth + this.gutter.offsetWidth + 12;
			if (left < view.scrollLeft + this.gutter.offsetWidth) view.scrollLeft = Math.max(0, left - this.gutter.offsetWidth - 40);
			else if (left > view.scrollLeft + view.clientWidth - 30) view.scrollLeft = left - view.clientWidth + 80;
		}

		focus() { this.input.focus({ preventScroll: true }); }

		setVim(on) {
			this.vimOn = on;
			this.input.classList.toggle("normal", on && this.vimMode !== "insert");
			if (on) { this.vim.start(); } else { this.vim.stop(); this.visual = null; this.vimMode = "insert"; this.app.vimMode(""); }
			this.render();
		}

		// what the vim engine uses of this pane
		vimHost() {
			const pane = this;
			return {
				text: () => pane.input.value,
				cursor: () => pane.input.selectionStart,
				set(text, cursor) {
					if (text !== pane.input.value) { pane.input.value = text; pane.app.textChanged(text, null); }
					pane.input.setSelectionRange(cursor, cursor);
					pane.caretMoved();
				},
				mode(name) {
					pane.vimMode = name;
					pane.input.classList.toggle("normal", name !== "insert");
					pane.app.vimMode(name);
					pane.render();
				},
				pending: (keys) => pane.app.vimPending(keys),
				message: (text) => pane.app.say(text),
				selection(anchor, cursor, kind) {
					if (!kind) { pane.visual = null; return; }
					const text = pane.input.value;
					let from = Math.min(anchor, cursor), to = Math.max(anchor, cursor) + 1;
					if (kind === "line") { from = text.lastIndexOf("\n", from - 1) + 1; const end = text.indexOf("\n", to - 1); to = end < 0 ? text.length : end; }
					pane.visual = { from, to: Math.min(to, text.length) };
					pane.render();
				},
				undo: () => pane.app.undo(),
				redo: () => pane.app.redo(),
				prompt: (prefix, done) => pane.app.commandLine(prefix, done),
				ex: (command) => pane.app.exCommand(command),
				reveal: () => pane.scrollTo(pane.input.selectionStart),
				breakUndo: () => { pane.doc.lastGroup = null; },
			};
		}
	}

	root.CodePane = CodePane;
})(typeof window !== "undefined" ? window : globalThis);
