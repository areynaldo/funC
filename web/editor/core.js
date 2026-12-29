// The document as the page sees it: the tables the wasm module writes, read once per change into plain arrays, and the
// edits that change it. No DOM in here, so the same file runs in node (web/editor/check_editor.js).
//
//     const doc = await FuncDoc.load("func.wasm");
//     doc.open("main :: proc() {}", "odin");      // parse text in a view
//     doc.n, doc.kind(row), doc.atom(row)           // the tree, a row per node in preorder: row 0 is the root
//     doc.move(uid, parentUid, field, index)        // edit the tree; the text follows
//
// A node is named by its uid, which survives edits. A row is only good until the next change.
(function (root) {
	const ROW = 11; // numbers per node: node, uid, kind, parent, field, item, start, end, atom start, atom length, flags
	const NONE = 0xffffffff;
	const encoder = new TextEncoder();
	const decoder = new TextDecoder();

	const EDIT_NOTES = [
		"",
		"that node is gone",
		"that place does not take it",
		"a node can't go inside itself",
		"it can't leave where it is",
		"the result does not read back in this view",
	];

	async function load(url) {
		const language = await FuncLanguage.load(url);
		const { wasm, memory } = language;
		const bytesAt = (pointer, length) => new Uint8Array(memory.buffer, pointer, length);
		const doc = new Document(language, wasm, memory, bytesAt);
		wasm.schema_json();
		doc.schema = prepare_schema(JSON.parse(decoder.decode(bytesAt(wasm.result_pointer(), wasm.result_length()))));
		return doc;
	}

	// kinds by name and the sets the page colours by, as arrays of flags
	function prepare_schema(raw) {
		const count = raw.kinds.length;
		const flags = (list) => {
			const set = new Uint8Array(count);
			for (const kind of list) set[kind] = 1;
			return set;
		};
		const byName = {};
		raw.kinds.forEach((kind, index) => (byName[kind.name] = index));
		return {
			kinds: raw.kinds,
			byName,
			expression: flags(raw.expression),
			type: flags(raw.type),
			statement: flags(raw.statement),
			declaration: flags(raw.declaration),
			needsItem: flags(raw.needs_item),
			allows: raw.kinds.map((kind) => kind.fields.map((field) => flags(field.allow))),
		};
	}

	class Document {
		constructor(language, wasm, memory, bytesAt) {
			this.language = language;
			this.wasm = wasm;
			this.memory = memory;
			this.bytesAt = bytesAt;
			this.text = "";
			this.view = "";
			this.n = 0;
			this.rows = new Uint32Array(0);
			this.tokens = new Uint32Array(0);
			this.problems = [];
			this.version = 0; // counts changes, so a view can tell whether it is up to date
			this.undoStack = [];
			this.redoStack = [];
			this.atomCache = new Map();
		}

		// ---- reading ----

		kind(row) { return this.rows[row * ROW + 2]; }
		uid(row) { return this.rows[row * ROW + 1]; }
		node(row) { return this.rows[row * ROW]; }
		parent(row) { const parent = this.rows[row * ROW + 3]; return parent === NONE ? -1 : parent; }
		field(row) { return this.rows[row * ROW + 4]; }
		item(row) { return this.rows[row * ROW + 5]; }
		start(row) { return this.rows[row * ROW + 6]; }
		end(row) { return this.rows[row * ROW + 7]; }
		flags(row) { return this.rows[row * ROW + 10]; }
		kindName(row) { return this.schema.kinds[this.kind(row)].name; }

		atom(row) {
			const start = this.rows[row * ROW + 8];
			const length = this.rows[row * ROW + 9];
			if (!length) return "";
			if (!this.atomCache.has(row)) this.atomCache.set(row, decoder.decode(this.atoms.subarray(start, start + length)));
			return this.atomCache.get(row);
		}

		// the field definition a row sits in, in its parent's kind
		fieldOf(row) {
			const parent = this.parent(row);
			return parent < 0 ? null : this.schema.kinds[this.kind(parent)].fields[this.field(row)];
		}

		// `_hole`: a value that is still to be written
		isHole(row) { return this.kindName(row) === "id" && this.atom(row) === "_hole"; }
		rowOfUid(uid) { const row = this.byUid.get(uid); return row === undefined ? -1 : row; }
		typeOf(row) {
			this.wasm.type_of(this.node(row));
			return decoder.decode(this.bytesAt(this.wasm.result_pointer(), this.wasm.result_length()));
		}

		// whether `row` is `ancestor` or below it
		inside(row, ancestor) { return row >= ancestor && row <= this.last[ancestor]; }

		// the deepest node whose text includes the byte at `offset`, or -1
		nodeAt(offset) {
			if (this.n === 0) return -1;
			let row = 0;
			for (;;) {
				const kids = this.children[row];
				let low = 0, high = kids.length - 1, found = -1;
				while (low <= high) {
					const middle = (low + high) >> 1;
					const child = kids[middle];
					if (this.start(child) > offset) high = middle - 1;
					else if (this.end(child) <= offset) low = middle + 1;
					else { found = child; break; }
				}
				if (found < 0) return row;
				row = found;
			}
		}

		// text positions are UTF-8 bytes in the module and UTF-16 units here
		indexOfByte(byte) { return this.toIndex ? this.toIndex[Math.min(byte, this.toIndex.length - 1)] : byte; }
		// the comments written around a node: the lines right above it (no blank line between), and one after it on its line.
		// They are the comment tokens of the text, so they are the same in every syntax. `before` and `after` are the words without the marker
		commentsOf(row) {
			if (this.commentsFor !== this.tokens) {
				this.commentsFor = this.tokens;
				this.commentList = [];
				for (let at = 0; at < this.tokens.length; at += 5) {
					if (this.tokens[at + 2] === 4) this.commentList.push({ start: this.tokens[at], end: this.tokens[at] + this.tokens[at + 1] });
				}
			}
			const list = this.commentList;
			const words = (comment) => this.text.slice(this.indexOfByte(comment.start), this.indexOfByte(comment.end)).replace(/^\s*(\/\*+|\/\/+!?|#+|--+|;+)\s?/, "").replace(/\*\/\s*$/, "").trim();
			const between = (from, to) => this.text.slice(this.indexOfByte(from), this.indexOfByte(to));
			const start = this.start(row), end = this.end(row);
			const before = [];
			let edge = start;
			for (let at = list.length - 1; at >= 0; at--) {
				if (list[at].end > edge) continue;
				const gap = between(list[at].end, edge);
				if (!/^\s*$/.test(gap) || (gap.match(/\n/g) || []).length > 1) break;
				before.unshift(words(list[at]));
				edge = list[at].start;
			}
			const next = list.find((comment) => comment.start >= end);
			const after = next && /^[ \t]*$/.test(between(end, next.start)) ? words(next) : "";
			return { before, after, any: before.length > 0 || after !== "" };
		}

		byteOfIndex(index) { return this.toByte ? this.toByte[Math.min(index, this.toByte.length - 1)] : index; }

		// ---- changing ----

		// parse text typed in the current view, or in `view`. Returns the number of syntax errors, -1 when unreadable
		open(text, view = this.view, group = null) {
			const before = { text: this.text, view: this.view };
			const [textPointer, textLength] = this.language.put(text);
			const [viewPointer, viewLength] = this.language.put(view);
			const problems = this.wasm.doc_open(textPointer, textLength, viewPointer, viewLength);
			this.wasm.dealloc(textPointer);
			this.wasm.dealloc(viewPointer);
			if (problems < 0) { this.refresh(false); return -1; }
			this.view = view;
			if (before.text !== "" && (before.text !== text || before.view !== view)) this.remember(before, group);
			this.refresh(true);
			return this.syntaxErrors;
		}

		// show the same program in another view
		setView(view) {
			if (view === this.view) return 0;
			const before = { text: this.text, view: this.view };
			const [pointer, length] = this.language.put(view);
			const code = this.wasm.doc_view(pointer, length);
			this.wasm.dealloc(pointer);
			if (code === 0) { this.view = view; this.remember(before, null); this.refresh(true); }
			return code;
		}

		move(uid, parentUid, field, index) { return this.edit(() => this.wasm.edit_move(uid, parentUid, field, index)); }
		remove(uid) { return this.edit(() => this.wasm.edit_delete(uid)); }
		insert(kind, parentUid, field, index) { return this.edit(() => this.wasm.edit_insert(kind, parentUid, field, index)); }
		duplicate(uid) { return this.edit(() => this.wasm.edit_duplicate(uid)); }
		setAtom(uid, text) {
			return this.edit(() => {
				const [pointer, length] = this.language.put(text);
				const code = this.wasm.edit_atom(uid, pointer, length);
				this.wasm.dealloc(pointer);
				return code;
			});
		}

		// run an edit of the tree. It only applies to text that reads as a program
		edit(run) {
			if (this.syntaxErrors > 0) return 5;
			const before = { text: this.text, view: this.view };
			const code = run();
			if (code === 0) this.remember(before, this.currentGroup);
			this.refresh(code === 0);
			return code;
		}
		note(code) { return EDIT_NOTES[code] || "" }

		// edits made inside `run` are one undo step
		group(run) {
			const mark = this.undoStack.length;
			const result = run();
			if (this.undoStack.length > mark + 1) {
				const first = this.undoStack[mark];
				this.undoStack.length = mark;
				this.undoStack.push(first);
			}
			return result;
		}
		// edits with the same name in a row are one undo step (typing, dragging a number)
		coalesce(name, run) {
			this.currentGroup = name;
			try { return run(); } finally { this.currentGroup = null; }
		}

		// undo and redo hold text: a program is small, and text is what every view can read
		remember(before, group) {
			if (group && this.lastGroup === group && this.undoStack.length) {
				// typing in one burst is one undo step
			} else {
				this.undoStack.push(before);
				if (this.undoStack.length > 500) this.undoStack.shift();
			}
			this.lastGroup = group;
			this.redoStack.length = 0;
		}
		undo() { return this.step(this.undoStack, this.redoStack); }
		redo() { return this.step(this.redoStack, this.undoStack); }
		step(from, to) {
			const target = from.pop();
			if (!target) return false;
			to.push({ text: this.text, view: this.view });
			this.view = target.view;
			this.lastGroup = null;
			const [textPointer, textLength] = this.language.put(target.text);
			const [viewPointer, viewLength] = this.language.put(target.view);
			this.wasm.doc_open(textPointer, textLength, viewPointer, viewLength);
			this.wasm.dealloc(textPointer);
			this.wasm.dealloc(viewPointer);
			this.refresh(true);
			return true;
		}

		// read the tables the module wrote into plain arrays
		refresh(changed) {
			const { wasm, memory } = this;
			this.syntaxErrors = wasm.doc_syntax_errors();
			this.problems = this.readProblems();
			if (!changed && this.n > 0) return;
			this.n = wasm.doc_snapshot();
			this.rows = this.n ? new Uint32Array(memory.buffer, wasm.snapshot_pointer(), this.n * ROW).slice() : new Uint32Array(0);
			let atomEnd = 0;
			for (let row = 0; row < this.n; row++) atomEnd = Math.max(atomEnd, this.rows[row * ROW + 8] + this.rows[row * ROW + 9]);
			this.atoms = atomEnd ? this.bytesAt(wasm.atoms_pointer(), atomEnd).slice() : new Uint8Array(0);
			this.atomCache.clear();
			const tokenCount = wasm.doc_tokens();
			this.tokens = tokenCount ? new Uint32Array(memory.buffer, wasm.tokens_pointer(), tokenCount * 5).slice() : new Uint32Array(0);
			this.text = decoder.decode(this.bytesAt(wasm.doc_text_pointer(), wasm.doc_text_length()));
			this.index();
			this.positions();
			this.version++;
		}

		readProblems() {
			const { wasm } = this;
			const length = wasm.report_length();
			if (!length) return [];
			const text = decoder.decode(this.bytesAt(wasm.report_pointer(), length));
			return text.split("\n").filter(Boolean).map((line) => {
				const [start, end, severity, ...message] = line.split("\t");
				return { start: +start, end: +end, severity: +severity, message: message.join(" ") };
			});
		}

		// children, last descendant and uid lookup, from the preorder rows
		index() {
			const { n } = this;
			this.children = Array.from({ length: n }, () => []);
			this.last = new Uint32Array(n);
			this.byUid = new Map();
			for (let row = 0; row < n; row++) {
				this.last[row] = row;
				this.byUid.set(this.uid(row), row);
				const parent = this.parent(row);
				if (parent >= 0) this.children[parent].push(row);
			}
			for (let row = n - 1; row > 0; row--) {
				const parent = this.parent(row);
				if (this.last[row] > this.last[parent]) this.last[parent] = this.last[row];
				// the parser's span of a node can stop short of its last child (a procedure's ends before its body): cover the children
				if (this.rows[row * ROW + 7] > this.rows[parent * ROW + 7]) this.rows[parent * ROW + 7] = this.rows[row * ROW + 7];
				if (this.rows[row * ROW + 6] < this.rows[parent * ROW + 6]) this.rows[parent * ROW + 6] = this.rows[row * ROW + 6];
			}
		}

		positions() {
			const bytes = encoder.encode(this.text);
			if (bytes.length === this.text.length) { this.toIndex = this.toByte = null; return; }
			this.toIndex = new Uint32Array(bytes.length + 1);
			this.toByte = new Uint32Array(this.text.length + 1);
			let byte = 0, index = 0;
			for (const character of this.text) {
				const width = encoder.encode(character).length;
				for (let k = 0; k < width; k++) this.toIndex[byte + k] = index;
				for (let k = 0; k < character.length; k++) this.toByte[index + k] = byte;
				byte += width;
				index += character.length;
			}
			this.toIndex[byte] = index;
			this.toByte[index] = byte;
		}
	}

	root.FuncDoc = { load, ROW, NONE };
})(typeof window !== "undefined" ? window : globalThis);
