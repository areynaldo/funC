// The part of vim worth having in a small editor: modes, counts, motions, operators with motions and text objects, visual,
// registers, `.`, search and `:` commands. It knows nothing about the page: it asks its host for the text and the cursor
// and hands back the changed text (see code.js, and web/editor/check_vim.js for it driven by a plain string).
//
//     host.text(), host.cursor()                     what there is
//     host.set(text, cursor)                         the new text and where the cursor is (text may be the same)
//     host.mode(name), host.pending(keys), host.message(text), host.selection(anchor, cursor, kind)
//     host.undo(), host.redo(), host.prompt(prefix, done), host.ex(command), host.reveal(), host.breakUndo()
(function (root) {
	const OPERATORS = new Set(["d", "c", "y", ">", "<"]);
	const MOTIONS = new Set(["h", "l", "j", "k", "w", "W", "b", "B", "e", "E", "0", "^", "$", "G", "{", "}", "%", ";", ",", "n", "N", "C-d", "C-u", "C-f", "C-b"]);
	const CTRL_KEYS = new Set(["C-r", "C-d", "C-u", "C-f", "C-b", "C-["]);
	const isDigit = (key) => key.length === 1 && key >= "0" && key <= "9";
	const ARROWS = { ArrowLeft: "h", ArrowRight: "l", ArrowUp: "k", ArrowDown: "j" };

	// 0 blank, 1 word, 2 punctuation; for the big motions anything that is not blank is one kind
	const kindOf = (character, big) => (character === undefined || /\s/.test(character) ? 0 : big ? 1 : /\w/.test(character) ? 1 : 2);
	const lineStart = (text, at) => (at <= 0 ? 0 : text.lastIndexOf("\n", at - 1) + 1);
	const lineEnd = (text, at) => { const found = text.indexOf("\n", at); return found < 0 ? text.length : found; };
	const firstNonBlank = (text, at) => { let index = lineStart(text, at); while (text[index] === " " || text[index] === "\t") index++; return index; };
	const lineCount = (text) => text.split("\n").length;
	const lineAt = (text, number) => { let index = 0; for (let line = 0; line < number; line++) { const next = text.indexOf("\n", index); if (next < 0) return lineStart(text, text.length); index = next + 1; } return index; };
	const clampNormal = (text, at) => { const start = lineStart(text, at), end = lineEnd(text, at); return end > start && at >= end ? end - 1 : Math.max(at, start); };
	const PAIRS = { "(": ")", "[": "]", "{": "}", "<": ">" };
	const CLOSERS = { ")": "(", "]": "[", "}": "{", ">": "<" };

	class Vim {
		constructor(host) {
			this.host = host;
			this.state = "normal"; // normal, insert, visual, line
			this.keys = [];
			this.register = { text: "", line: false };
			this.want = null; // the column j and k try to keep
			this.anchor = 0;
			this.lastFind = null;
			this.search = null;
			this.lastChange = null;
			this.replaying = false;
			this.insertStart = 0;
			this.insertCommand = null;
		}

		setState(state) {
			this.state = state;
			this.host.mode(state);
			if (state !== "visual" && state !== "line") this.host.selection(0, 0, null);
		}

		start() { this.setState("normal"); this.keys = []; this.host.pending(""); }
		stop() { this.state = "insert"; this.host.selection(0, 0, null); }

		// whether the key was used; false lets the page handle it (typing in insert mode, ctrl-c, ...)
		handle(event) {
			const key = this.name(event);
			if (key === null) return false;
			if (this.state === "insert") {
				if (key === "Esc" || key === "C-[") { this.leaveInsert(); return true; }
				return false;
			}
			if (key === "Esc" || key === "C-[") {
				this.keys = [];
				this.host.pending("");
				if (this.state !== "normal") this.setState("normal");
				return true;
			}
			if (key === "C-r" && this.keys.length === 0) { this.host.redo(); return true; }
			this.keys.push(key);
			const parsed = this.parse(this.keys);
			if (parsed.more) { this.host.pending(this.keys.join("")); return true; }
			const keys = this.keys;
			this.keys = [];
			this.host.pending("");
			if (!parsed.invalid) this.run(parsed, keys);
			return true;
		}

		name(event) {
			const key = event.key;
			if (key === "Escape") return "Esc";
			if (event.altKey) return null;
			const control = event.ctrlKey || event.metaKey;
			if (key === "Shift" || key === "Control" || key === "Alt" || key === "Meta") return null;
			if (ARROWS[key] && !control) return ARROWS[key];
			if (key.length !== 1) return key === "Enter" || key === "Backspace" ? (this.state === "insert" ? null : key === "Enter" ? "j" : "h") : null;
			if (control) { const name = "C-" + key.toLowerCase(); return CTRL_KEYS.has(name) ? name : null; }
			return key;
		}

		// ---- reading keys ----

		parse(keys) {
			const visual = this.state === "visual" || this.state === "line";
			let at = 0;
			const readCount = () => {
				let number = null;
				while (at < keys.length && isDigit(keys[at]) && !(number === null && keys[at] === "0")) { number = (number ?? 0) * 10 + Number(keys[at]); at++; }
				return number;
			};
			let count = readCount();
			if (at >= keys.length) return { more: true };
			const key = keys[at];
			if (visual && OPERATORS.has(key)) return { visualOp: key, count };
			if (visual && (key === "i" || key === "a")) {
				if (at + 1 >= keys.length) return { more: true };
				return { object: key + keys[at + 1], count };
			}
			if (OPERATORS.has(key)) {
				at++;
				const second = readCount();
				if (second !== null) count = (count ?? 1) * second;
				if (at >= keys.length) return { more: true };
				const next = keys[at];
				if (next === key) return { op: key, line: true, count };
				if (next === "i" || next === "a") {
					if (at + 1 >= keys.length) return { more: true };
					return { op: key, object: next + keys[at + 1], count };
				}
				const motion = this.readMotion(keys, at);
				if (motion === null) return { invalid: true };
				if (motion.more) return motion;
				return { op: key, motion: motion.motion, arg: motion.arg, count };
			}
			const motion = this.readMotion(keys, at);
			if (motion && motion.more) return motion;
			if (motion) return { motion: motion.motion, arg: motion.arg, count };
			if (key === "r") return at + 1 >= keys.length ? { more: true } : { command: "r", arg: keys[at + 1], count };
			if (key === "g" || key === "Z") return { invalid: true };
			return { command: key, count };
		}

		readMotion(keys, at) {
			const key = keys[at];
			if (MOTIONS.has(key)) return { motion: key };
			if (key === "g") {
				if (at + 1 >= keys.length) return { more: true };
				return keys[at + 1] === "g" ? { motion: "gg" } : null;
			}
			if (key === "f" || key === "F" || key === "t" || key === "T") {
				if (at + 1 >= keys.length) return { more: true };
				return { motion: key, arg: keys[at + 1] };
			}
			return null;
		}

		// ---- doing it ----

		run(parsed, keys) {
			const host = this.host;
			const text = host.text();
			let cursor = clampNormal(text, host.cursor());
			const count = parsed.count;
			if (parsed.visualOp) return this.visualOperator(parsed.visualOp, text, cursor);
			if (parsed.object && !parsed.op) {
				const range = this.objectRange(parsed.object, text, cursor);
				if (range) { this.anchor = range[0]; this.moveTo(range[1] - 1, text); }
				return;
			}
			if (parsed.op) return this.operate(parsed, text, cursor, keys);
			if (parsed.motion) {
				const result = this.motion(parsed.motion, parsed.arg, count, text, cursor, false);
				if (result) this.moveTo(result.at, text, parsed.motion === "j" || parsed.motion === "k" || parsed.motion === "C-d" || parsed.motion === "C-u");
				return;
			}
			this.command(parsed.command, parsed.arg, count, text, cursor, keys);
		}

		moveTo(at, text, vertical = false) {
			const visual = this.state === "visual" || this.state === "line";
			const clamped = visual ? Math.min(at, Math.max(text.length - 1, 0)) : clampNormal(text, at);
			if (!vertical) this.want = null;
			this.host.set(text, clamped);
			if (visual) this.host.selection(this.anchor, clamped, this.state);
			this.host.reveal();
		}

		// where a motion goes: { at, kind: "excl" | "incl" | "line" }, null when it can't
		motion(name, argument, count, text, cursor, forOperator) {
			const times = count ?? 1;
			const start = lineStart(text, cursor), end = lineEnd(text, cursor);
			switch (name) {
				case "h": return cursor > start ? { at: Math.max(start, cursor - times), kind: "excl" } : null;
				case "l": {
					const limit = forOperator ? end : Math.max(start, end - 1);
					return cursor < limit || forOperator ? { at: Math.min(limit, cursor + times), kind: "excl" } : null;
				}
				case "j": case "k": case "C-d": case "C-u": case "C-f": case "C-b": {
					const down = name === "j" || name === "C-d" || name === "C-f";
					const amount = name === "j" || name === "k" ? times : name === "C-f" || name === "C-b" ? 20 : 10;
					const line = text.slice(0, cursor).split("\n").length - 1;
					const target = Math.max(0, Math.min(lineCount(text) - 1, line + (down ? amount : -amount)));
					if (target === line && !(name === "C-d" || name === "C-u")) return null;
					if (this.want === null) this.want = cursor - start;
					const from = lineAt(text, target);
					return { at: Math.min(from + this.want, Math.max(from, lineEnd(text, from) - (forOperator ? 0 : 1))), kind: "line" };
				}
				case "0": return { at: start, kind: "excl" };
				case "^": return { at: firstNonBlank(text, cursor), kind: "excl" };
				case "$": {
					let to = cursor;
					for (let step = 1; step < times; step++) to = lineEnd(text, to) + 1;
					const last = Math.min(lineEnd(text, to), text.length);
					return { at: forOperator ? last : Math.max(lineStart(text, last), last - 1), kind: forOperator ? "excl" : "incl", dollar: true };
				}
				case "G": { const line = count === null || count === undefined ? lineCount(text) - 1 : Math.min(count - 1, lineCount(text) - 1); return { at: firstNonBlank(text, lineAt(text, line)), kind: "line" }; }
				case "gg": { const line = count === null || count === undefined ? 0 : Math.min(count - 1, lineCount(text) - 1); return { at: firstNonBlank(text, lineAt(text, line)), kind: "line" }; }
				case "w": case "W": return { at: this.wordForward(text, cursor, times, name === "W", forOperator), kind: "excl" };
				case "b": case "B": return { at: this.wordBack(text, cursor, times, name === "B"), kind: "excl" };
				case "e": case "E": return { at: this.wordEnd(text, cursor, times, name === "E"), kind: "incl" };
				case "{": case "}": return { at: this.paragraph(text, cursor, name === "}" ? times : -times), kind: "excl" };
				case "%": { const at = this.matching(text, cursor); return at < 0 ? null : { at, kind: "incl" }; }
				case "f": case "F": case "t": case "T": return this.find(name, argument, times, text, cursor, true);
				case ";": case ",": {
					if (!this.lastFind) return null;
					const [kind, character] = this.lastFind;
					const flipped = name === "," ? { f: "F", F: "f", t: "T", T: "t" }[kind] : kind;
					return this.find(flipped, character, times, text, cursor, false);
				}
				case "n": case "N": return this.searchNext(name === "N", text, cursor);
			}
			return null;
		}

		find(kind, character, times, text, cursor, remember) {
			if (remember) this.lastFind = [kind, character];
			const start = lineStart(text, cursor), end = lineEnd(text, cursor);
			let at = cursor;
			for (let step = 0; step < times; step++) {
				const skip = (kind === "t" || kind === "T") && step === 0 && this.lastFind && !remember ? 1 : 0;
				const found = kind === "f" || kind === "t" ? text.indexOf(character, at + 1 + skip) : text.lastIndexOf(character, at - 1 - skip);
				if (found < start || found >= end || found < 0) return null;
				at = found;
			}
			if (kind === "t") at -= 1;
			if (kind === "T") at += 1;
			return { at, kind: kind === "F" || kind === "T" ? "excl" : "incl" };
		}

		wordForward(text, cursor, times, big, forOperator) {
			let at = cursor;
			for (let step = 0; step < times; step++) {
				const lineLimit = lineEnd(text, at);
				const kind = kindOf(text[at], big);
				if (kind !== 0) while (at < text.length && kindOf(text[at], big) === kind) at++;
				while (at < text.length && kindOf(text[at], big) === 0) {
					if (text[at] === "\n" && text[at + 1] === "\n") { at++; break; }
					at++;
				}
				if (forOperator && step === times - 1 && at > lineLimit) return lineLimit;
			}
			return Math.min(at, text.length);
		}

		wordBack(text, cursor, times, big) {
			let at = cursor;
			for (let step = 0; step < times; step++) {
				at--;
				while (at > 0 && kindOf(text[at], big) === 0) at--;
				const kind = kindOf(text[at], big);
				while (at > 0 && kindOf(text[at - 1], big) === kind) at--;
			}
			return Math.max(at, 0);
		}

		wordEnd(text, cursor, times, big) {
			let at = cursor;
			for (let step = 0; step < times; step++) {
				at++;
				while (at < text.length && kindOf(text[at], big) === 0) at++;
				const kind = kindOf(text[at], big);
				while (at < text.length - 1 && kindOf(text[at + 1], big) === kind) at++;
			}
			return Math.min(at, Math.max(text.length - 1, 0));
		}

		paragraph(text, cursor, steps) {
			let at = cursor;
			for (let step = 0; step < Math.abs(steps); step++) {
				const direction = steps > 0 ? 1 : -1;
				at += direction;
				while (at > 0 && at < text.length && !(text[at] === "\n" && (text[at - 1] === "\n" || at === 0))) at += direction;
				at = Math.max(0, Math.min(text.length, at));
			}
			return at;
		}

		matching(text, cursor) {
			const end = lineEnd(text, cursor);
			let at = cursor;
			while (at < end && !(text[at] in PAIRS) && !(text[at] in CLOSERS)) at++;
			if (at >= end) return -1;
			const open = text[at] in PAIRS;
			const own = text[at], other = open ? PAIRS[own] : CLOSERS[own];
			let depth = 0;
			for (let index = at; open ? index < text.length : index >= 0; index += open ? 1 : -1) {
				if (text[index] === own) depth++;
				else if (text[index] === other && --depth === 0) return index;
			}
			return -1;
		}

		searchNext(backwards, text, cursor) {
			if (!this.search) return null;
			const flags = this.search.source === this.search.source.toLowerCase() ? "gi" : "g";
			const pattern = new RegExp(this.search.source, flags);
			const matches = [];
			for (let found = pattern.exec(text); found; found = pattern.exec(text)) { matches.push(found.index); if (found[0] === "") pattern.lastIndex++; }
			if (!matches.length) { this.host.message("no match for " + this.search.source); return null; }
			const forward = this.search.forward !== backwards;
			const target = forward ? matches.find((index) => index > cursor) ?? matches[0] : [...matches].reverse().find((index) => index < cursor) ?? matches[matches.length - 1];
			return { at: target, kind: "excl" };
		}

		// ---- text objects ----

		objectRange(object, text, cursor) {
			const around = object[0] === "a";
			const target = object[1];
			if (target === "w" || target === "W") {
				const big = target === "W";
				const kind = kindOf(text[cursor], big);
				let from = cursor, to = cursor + 1;
				while (from > 0 && kindOf(text[from - 1], big) === kind && text[from - 1] !== "\n") from--;
				while (to < text.length && kindOf(text[to], big) === kind && text[to] !== "\n") to++;
				if (around) { if (kind !== 0) while (to < text.length && (text[to] === " " || text[to] === "\t")) to++; }
				return [from, to];
			}
			if (target === '"' || target === "'" || target === "`") {
				const start = lineStart(text, cursor), end = lineEnd(text, cursor);
				const before = text.lastIndexOf(target, cursor - (text[cursor] === target ? 0 : 1));
				const open = before >= start ? before : text.indexOf(target, cursor);
				if (open < start || open >= end) return null;
				const close = text.indexOf(target, open + 1);
				if (close < 0 || close >= end) return null;
				return around ? [open, close + 1] : [open + 1, close];
			}
			const open = target in PAIRS ? target : target in CLOSERS ? CLOSERS[target] : target === "b" ? "(" : target === "B" ? "{" : null;
			if (!open) return null;
			const close = PAIRS[open];
			let depth = 0, from = -1;
			for (let index = cursor; index >= 0; index--) {
				if (text[index] === close && index !== cursor) depth++;
				else if (text[index] === open) { if (depth === 0) { from = index; break; } depth--; }
			}
			if (from < 0) return null;
			depth = 0;
			for (let index = from + 1; index < text.length; index++) {
				if (text[index] === open) depth++;
				else if (text[index] === close) { if (depth === 0) return around ? [from, index + 1] : [from + 1, index]; depth--; }
			}
			return null;
		}

		// ---- operators ----

		operate(parsed, text, cursor, keys) {
			let range;
			if (parsed.line) {
				const last = lineAt(text, text.slice(0, cursor).split("\n").length - 1 + (parsed.count ?? 1) - 1);
				range = { from: cursor, to: Math.max(cursor, Math.min(last, text.length)), line: true };
			} else if (parsed.object) {
				const object = this.objectRange(parsed.object, text, cursor);
				if (!object) return;
				range = { from: object[0], to: object[1], line: false };
			} else {
				let motion = parsed.motion;
				// `cw` changes the word, not the space after it
				if (parsed.op === "c" && (motion === "w" || motion === "W") && kindOf(text[cursor], motion === "W") !== 0) motion = motion === "w" ? "e" : "E";
				const result = this.motion(motion, parsed.arg, parsed.count, text, cursor, true);
				if (!result) return;
				const incl = result.kind === "incl" ? 1 : 0;
				range = { from: Math.min(cursor, result.at), to: Math.max(cursor, result.at) + incl, line: result.kind === "line" };
				if (result.kind === "excl" && result.at < cursor && result.dollar) range.to = cursor;
			}
			this.record(parsed.op !== "y", keys);
			this.apply(parsed.op, range, text, cursor);
		}

		visualOperator(op, text, cursor) {
			const low = Math.min(this.anchor, cursor), high = Math.max(this.anchor, cursor);
			const line = this.state === "line";
			const range = { from: low, to: line ? high : Math.min(high + 1, text.length), line };
			this.setState("normal");
			this.apply(op, range, text, cursor);
		}

		apply(op, range, text, cursor) {
			let { from, to } = range;
			if (range.line) {
				// both ends are somewhere inside their lines: take the lines whole, with the break that ends the last
				from = lineStart(text, from);
				to = lineEnd(text, to);
				if (to < text.length) to++; else if (from > 0 && op === "d") from--;
			}
			const taken = text.slice(from, to);
			if (op === ">" || op === "<") return this.indent(op, range, text, cursor);
			this.register = { text: range.line ? taken.replace(/^\n/, "").replace(/\n$/, "") + "\n" : taken, line: range.line };
			if (op === "y") {
				this.host.set(text, range.line ? cursor : from);
				this.host.message(range.line ? `${this.register.text.split("\n").length - 1} lines yanked` : "yanked");
				return;
			}
			if (op === "d") {
				const next = text.slice(0, from) + text.slice(to);
				this.host.set(next, 0);
				this.moveTo(range.line ? firstNonBlank(next, Math.min(lineStart(text, from), Math.max(next.length - 1, 0))) : from, next);
				return;
			}
			// change: lines keep an empty line to type on
			let next, at = from;
			if (range.line) {
				const indent = text.slice(from).match(/^[ \t]*/)[0];
				const stripped = taken.endsWith("\n") ? to - 1 : to;
				next = text.slice(0, from) + indent + text.slice(stripped);
				at = from + indent.length;
			} else next = text.slice(0, from) + text.slice(to);
			this.host.set(next, at);
			this.enterInsert(at);
		}

		indent(op, range, text, cursor) {
			const start = lineStart(text, range.from);
			const last = lineStart(text, Math.max(range.from, range.to - (range.line || text[range.to - 1] !== "\n" ? 0 : 1)));
			const lines = text.slice(start, lineEnd(text, last)).split("\n").map((line) => (op === ">" ? (line === "" ? line : "\t" + line) : line.replace(/^(\t| {1,4})/, "")));
			const next = text.slice(0, start) + lines.join("\n") + text.slice(lineEnd(text, last));
			this.record(true, null);
			this.host.set(next, 0);
			this.moveTo(firstNonBlank(next, start), next);
		}

		// ---- the one-key commands ----

		command(key, argument, count, text, cursor, keys) {
			const times = count ?? 1;
			const start = lineStart(text, cursor), end = lineEnd(text, cursor);
			switch (key) {
				case "i": this.record(true, keys); return this.enterInsert(cursor);
				case "a": this.record(true, keys); return this.enterInsert(end > start ? cursor + 1 : cursor);
				case "I": this.record(true, keys); return this.enterInsert(firstNonBlank(text, cursor));
				case "A": this.record(true, keys); return this.enterInsert(end);
				case "o": case "O": {
					this.record(true, keys);
					const indent = text.slice(start).match(/^[ \t]*/)[0];
					const at = key === "o" ? end : start;
					const next = key === "o" ? text.slice(0, end) + "\n" + indent + text.slice(end) : text.slice(0, start) + indent + "\n" + text.slice(start);
					const place = key === "o" ? end + 1 + indent.length : start + indent.length;
					this.host.set(next, place);
					return this.enterInsert(place);
				}
				case "x": case "X": {
					if (end === start) return;
					this.record(true, keys);
					const range = key === "x" ? [cursor, Math.min(cursor + times, end)] : [Math.max(start, cursor - times), cursor];
					this.register = { text: text.slice(range[0], range[1]), line: false };
					const next = text.slice(0, range[0]) + text.slice(range[1]);
					this.host.set(next, range[0]);
					return this.moveTo(range[0], next);
				}
				case "s": case "S": case "D": case "C": case "Y": {
					const doubled = { s: ["c", "l"], S: ["c", null], D: ["d", "$"], C: ["c", "$"], Y: ["y", null] }[key];
					const parsed = doubled[1] ? { op: doubled[0], motion: doubled[1], count } : { op: doubled[0], line: true, count };
					return this.operate(parsed, text, cursor, keys);
				}
				case "r": {
					if (end - cursor < times) return;
					this.record(true, keys);
					const next = text.slice(0, cursor) + argument.repeat(times) + text.slice(cursor + times);
					this.host.set(next, cursor);
					return this.moveTo(cursor + times - 1, next);
				}
				case "~": {
					this.record(true, keys);
					const piece = text.slice(cursor, Math.min(cursor + times, end));
					const next = text.slice(0, cursor) + [...piece].map((character) => (character === character.toUpperCase() ? character.toLowerCase() : character.toUpperCase())).join("") + text.slice(cursor + piece.length);
					this.host.set(next, cursor);
					return this.moveTo(cursor + piece.length, next);
				}
				case "J": {
					if (end >= text.length) return;
					this.record(true, keys);
					const rest = text.slice(end + 1).match(/^[ \t]*/)[0].length;
					const next = text.slice(0, end) + " " + text.slice(end + 1 + rest);
					this.host.set(next, end);
					return this.moveTo(end, next);
				}
				case "p": case "P": return this.paste(key === "p", times, text, cursor, keys);
				case "u": return this.host.undo();
				case ".": return this.repeat();
				case "v": case "V": {
					this.anchor = cursor;
					this.setState(key === "v" ? "visual" : "line");
					this.host.selection(this.anchor, cursor, this.state);
					return;
				}
				case "o": return;
				case ":": return this.host.prompt(":", (command) => this.ex(command));
				case "/": case "?": return this.host.prompt(key, (pattern) => {
					if (!pattern) return;
					this.search = { source: pattern, forward: key === "/" };
					const result = this.searchNext(false, this.host.text(), this.host.cursor());
					if (result) this.moveTo(result.at, this.host.text());
				});
				case "*": {
					const object = this.objectRange("iw", text, cursor);
					if (!object) return;
					this.search = { source: text.slice(object[0], object[1]).replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), forward: true };
					const result = this.searchNext(false, text, cursor);
					if (result) this.moveTo(result.at, text);
					return;
				}
			}
		}

		paste(after, times, text, cursor, keys) {
			if (!this.register.text) return;
			this.record(true, keys);
			const piece = this.register.text.repeat(times);
			if (this.register.line) {
				const end = lineEnd(text, cursor), start = lineStart(text, cursor);
				const at = after ? end : start;
				const next = after && end >= text.length ? text + "\n" + piece.replace(/\n$/, "") : text.slice(0, after ? end + 1 : at) + piece + text.slice(after ? end + 1 : at);
				const where = after ? end + 1 : start;
				this.host.set(next, where);
				return this.moveTo(firstNonBlank(next, where), next);
			}
			const at = after && lineEnd(text, cursor) > lineStart(text, cursor) ? cursor + 1 : cursor;
			const next = text.slice(0, at) + piece + text.slice(at);
			this.host.set(next, at + piece.length - 1);
			this.moveTo(at + piece.length - 1, next);
		}

		// ---- insert mode, `.` and `:` ----

		enterInsert(at) {
			this.insertStart = at;
			this.host.breakUndo();
			this.setState("insert");
			this.host.set(this.host.text(), at);
			this.host.reveal();
		}

		leaveInsert() {
			const text = this.host.text();
			const cursor = this.host.cursor();
			if (this.insertCommand && !this.replaying) this.insertCommand.insert = text.slice(this.insertStart, Math.max(cursor, this.insertStart));
			this.insertCommand = null;
			this.host.breakUndo();
			this.setState("normal");
			const start = lineStart(text, cursor);
			this.host.set(text, cursor > start ? cursor - 1 : cursor);
			this.host.reveal();
		}

		record(isChange, keys) {
			if (!isChange || this.replaying || !keys) return;
			this.lastChange = { keys: [...keys], insert: null };
			this.insertCommand = this.lastChange;
		}

		repeat() {
			if (!this.lastChange) return;
			const change = this.lastChange;
			this.replaying = true;
			try {
				for (const key of change.keys) {
					const parsed = this.parse([...this.keys, key]);
					if (parsed.more) { this.keys.push(key); continue; }
					const keys = [...this.keys, key];
					this.keys = [];
					if (!parsed.invalid) this.run(parsed, keys);
				}
				if (this.state === "insert") {
					if (change.insert) {
						const text = this.host.text(), at = this.host.cursor();
						this.host.set(text.slice(0, at) + change.insert + text.slice(at), at + change.insert.length);
					}
					this.leaveInsert();
				}
			} finally { this.replaying = false; }
		}

		ex(command) {
			const text = this.host.text();
			if (/^\d+$/.test(command)) return this.moveTo(firstNonBlank(text, lineAt(text, Number(command) - 1)), text);
			const substitute = command.match(/^(%?)s\/((?:\\.|[^/])*)\/((?:\\.|[^/])*)\/?([gi]*)$/);
			if (substitute) {
				const [, whole, pattern, replacement, flags] = substitute;
				const cursor = this.host.cursor();
				const from = whole ? 0 : lineStart(text, cursor), to = whole ? text.length : lineEnd(text, cursor);
				let expression;
				try { expression = new RegExp(pattern, flags.includes("g") ? "g" : ""); } catch (error) { return this.host.message("bad pattern"); }
				const next = text.slice(0, from) + text.slice(from, to).replace(expression, replacement) + text.slice(to);
				this.host.set(next, Math.min(cursor, next.length));
				return;
			}
			if (command === "u" || command === "undo") return this.host.undo();
			if (command === "redo") return this.host.redo();
			this.host.ex(command);
		}
	}

	root.FuncVim = { Vim };
})(typeof window !== "undefined" ? window : globalThis);
