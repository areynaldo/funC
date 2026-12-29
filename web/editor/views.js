// How a node looks, apart from any syntax, and the registry of custom views.
//
// A custom view is a plain object. It says which nodes it takes and gives their HTML; whatever it shows is still the tree,
// so a click, a drag or a value typed into it is an edit of the tree like any other:
//
//     FuncViews.register({
//         name: "swatch",
//         match(doc, row) { return doc.kindName(row) === "literal" && doc.atom(doc.children[row][0]) === "Color"; },
//         render(doc, row, ctx) { return `<span class="n" data-uid="${doc.uid(row)}" data-view="swatch">…</span>`; },
//         handle(type, event, element, ctx) { ... ctx.setAtom(uid, "255") ... },   // optional; return true to claim a gesture
//     });
//
// `ctx.child(row)` is the usual look of any node, so a view can nest the others (a table's cells are nodes).
(function (root) {
	const views = [];

	function register(view) {
		if (view.enabled === undefined) view.enabled = true;
		views.push(view);
		return view;
	}
	function find(doc, row) {
		for (let index = views.length - 1; index >= 0; index--) {
			if (views[index].enabled && views[index].match(doc, row)) return views[index];
		}
		return null;
	}
	function named(name) { return views.find((view) => view.name === name); }

	// ---- what a kind is called and coloured ----

	const LABELS = {
		proc: "fn", proc_literal: "fn", var: "let", typed_var: "let", multi_var: "let", const: "const", for_range: "for",
		for_through: "for", for_each: "for", for_pair: "for", while: "while", else_if: "else if", expr: "do", assign: "set",
		multi_assign: "set", add_assign: "add to", sub_assign: "sub from", mul_assign: "mul by", div_assign: "div by",
		type_switch: "switch", unparsed: "?!", bit_set: "bitset", struct: "struct", id: "name", int: "int", str: "text",
		float: "float", char: "char", proc_type: "fn type", dynamic_array: "dynamic", soa_array: "soa", slice_of: "slice",
		or_return: "or return", qualified_type: "qualified", generic_type: "generic", no_bounds_check: "no checks",
	};
	const label = (name) => LABELS[name] || name.replace(/_/g, " ");

	const DECLARATIONS = new Set(["proc", "struct", "union", "enum", "bit_set", "distinct", "alias", "const", "import", "directive"]);
	const LITERALS = new Set(["int", "float", "str", "char"]);
	const MISC = new Set(["file", "param", "member", "block", "case", "else_if", "no_bounds_check", "unparsed"]);

	function category(doc, kind) {
		const name = doc.schema.kinds[kind].name;
		if (DECLARATIONS.has(name)) return "decl";
		if (MISC.has(name)) return name === "else_if" ? "stmt" : "misc";
		if (LITERALS.has(name)) return "lit";
		if (name === "id" || name === "caller") return "name";
		if (doc.schema.statement[kind]) return "stmt";
		if (doc.schema.type[kind]) return "type";
		if (doc.schema.expression[kind]) return "expr";
		return "misc";
	}

	// ---- templates: how a node reads in blocks, `{field}` for what it holds, `‹...›` dropped when a field in it is empty ----

	const BINARY = { add: "+", sub: "-", mul: "×", div: "÷", mod: "%", eq: "==", ne: "≠", lt: "<", le: "≤", gt: ">", ge: "≥", and: "and", or: "or", in: "in", bit_or: "|", bit_and: "&", bit_xor: "~", shl: "<<", shr: ">>" };
	const TEMPLATES = {
		call: "{function}({arguments})", select: "{base}.{name}", index: "{base}[{index}]", deref: "{operand}^",
		slice_of: "{base}[{low}:{high}]", or_return: "{operand} or_return", neg: "-{operand}", not: "not {operand}", bit_not: "~{operand}",
		address: "&amp;{operand}", literal: "{type}{{elements}}", field: "{name} = {value}", id: "{name}", int: "{value}", float: "{value}",
		str: "“{value}”", char: "‘{value}’", type: "{name}", poly: "${name}", caller: "`{name}", pointer: "^{element}", slice: "[]{element}",
		array: "[{length}]{element}", soa_array: "#soa[{length}]{element}", dynamic_array: "[dynamic]{element}", map_type: "map[{key}]{value}",
		variadic: "..{element}", tuple_type: "({types})", tuple: "{first}, {second}‹, {rest}›", proc_type: "proc({parameters})‹ → {result}›",
		param: "{name}: {type}", member: "{name}‹ = {value}›", qualified_type: "{package}.{name}", generic_type: "{name}({arguments})",
		proc_literal: "fn({parameters})‹ → {result}›",
		// statements that fit on one line
		var: "{name} := {value}", typed_var: "{name}: {type}‹ = {value}›", const: "{name} :: {value}", multi_var: "{names} := {value}",
		assign: "{target} = {value}", multi_assign: "{targets} = {value}", add_assign: "{target} += {value}", sub_assign: "{target} -= {value}",
		mul_assign: "{target} *= {value}", div_assign: "{target} /= {value}", return: "‹{value}›", expr: "{expression}", defer: "{statement}",
		break: "", continue: "", import: "‹{alias} ›{path}", alias: "{name} :: {type}", distinct: "{name} :: {base}", bit_set: "{name} :: {element}",
	};
	for (const [name, symbol] of Object.entries(BINARY)) TEMPLATES[name] = `{left} <span class="sym">${symbol.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")}</span> {right}`;

	// the fields that make a node a box: what goes below its header, one item to a line
	const VERTICAL = new Set(["statements", "declarations", "body", "then", "otherwise", "fields", "members", "variants", "cases"]);
	// a statement that is a single line even though a template can say it (a `let` is not a box)
	const LINE_KINDS = new Set(["var", "typed_var", "const", "multi_var", "assign", "multi_assign", "add_assign", "sub_assign", "mul_assign", "div_assign", "return", "expr", "defer", "break", "continue", "import", "alias", "distinct", "bit_set", "param", "member", "directive"]);

	// ---- built-in views ----

	const child = (doc, row, name) => {
		const fields = doc.schema.kinds[doc.kind(row)].fields;
		return doc.children[row].find((kid) => fields[doc.field(kid)].name === name) ?? -1;
	};
	const items = (doc, row, name) => doc.children[row].filter((kid) => doc.schema.kinds[doc.kind(row)].fields[doc.field(kid)].name === name);
	const isKind = (doc, row, name) => row >= 0 && doc.kindName(row) === name;

	// an array of records as a table: a row per record, a column per field
	register({
		name: "table",
		match(doc, row) {
			if (!isKind(doc, row, "literal")) return false;
			const rows = items(doc, row, "elements");
			return rows.length >= 2 && rows.every((kid) => isKind(doc, kid, "literal"));
		},
		render(doc, row, ctx) {
			const rows = items(doc, row, "elements");
			const columns = [];
			const cellsOf = rows.map((record) => {
				const cells = new Map();
				items(doc, record, "elements").forEach((cell, position) => {
					const named = isKind(doc, cell, "field");
					const key = named ? doc.atom(cell) : "#" + position;
					if (!columns.includes(key)) columns.push(key);
					cells.set(key, named ? child(doc, cell, "value") : cell);
				});
				return cells;
			});
			const typeRow = child(doc, rows[0], "type");
			const head = columns.map((key) => `<th>${ctx.esc(key.startsWith("#") ? "" : key)}</th>`).join("");
			const body = rows.map((record, index) => {
				const cells = columns.map((key) => `<td>${cellsOf[index].has(key) ? ctx.child(cellsOf[index].get(key)) : ""}</td>`).join("");
				return `<tr class="n" data-uid="${doc.uid(record)}"><td class="grip own" title="drag to move the row">⋮⋮</td>${cells}</tr>`;
			}).join("");
			const title = typeRow >= 0 ? ctx.esc(doc.atom(typeRow)) : "";
			return `<table class="tbl n" data-uid="${doc.uid(row)}" data-view="table"><thead><tr><th class="own">${title}</th>${head}</tr></thead>` +
				`<tbody>${body}</tbody><tfoot><tr><td class="add" colspan="${columns.length + 1}" data-act="add-row" title="copy the last row">+ row</td></tr></tfoot></table>`;
		},
		handle(type, event, element, ctx) {
			if (type !== "click" || !event.target.closest("[data-act=add-row]")) return false;
			const rows = items(ctx.doc, ctx.row, "elements");
			ctx.apply(() => ctx.doc.duplicate(ctx.doc.uid(rows[rows.length - 1])));
			return true;
		},
	});

	// Color{255, 128, 0} with a colour picker beside it
	const COLOR_TYPES = /^(Color|Colour|Rgb|Rgba|RGB|RGBA)$/;
	const colorChannels = (doc, row) => {
		const typeRow = child(doc, row, "type");
		if (typeRow < 0 || !COLOR_TYPES.test(doc.atom(typeRow))) return null;
		const elements = items(doc, row, "elements").map((kid) => (isKind(doc, kid, "field") ? child(doc, kid, "value") : kid));
		if (elements.length < 3 || elements.length > 4 || !elements.every((kid) => isKind(doc, kid, "int"))) return null;
		return elements;
	};
	register({
		name: "color",
		match(doc, row) { return isKind(doc, row, "literal") && colorChannels(doc, row) !== null; },
		render(doc, row, ctx) {
			const channels = colorChannels(doc, row).map((kid) => Math.max(0, Math.min(255, parseInt(doc.atom(kid), 10) || 0)));
			const hex = "#" + channels.slice(0, 3).map((value) => value.toString(16).padStart(2, "0")).join("");
			return `<span class="n pill c-lit" data-uid="${doc.uid(row)}" data-view="color">` +
				`<input type="color" class="swatch" value="${hex}" data-view="color" data-uid="${doc.uid(row)}" title="pick a colour">${ctx.plain(row)}</span>`;
		},
		handle(type, event, element, ctx) {
			if (type !== "change" || element.type !== "color") return false;
			const channels = colorChannels(ctx.doc, ctx.row).map((kid) => ctx.doc.uid(kid));
			const hex = element.value;
			ctx.apply(() => ctx.doc.group(() => {
				for (let index = 0; index < 3; index++) ctx.doc.setAtom(channels[index], String(parseInt(hex.slice(1 + index * 2, 3 + index * 2), 16)));
				return 0;
			}));
			return true;
		},
	});

	// a number you can drag sideways to change
	register({
		name: "number",
		match(doc, row) { return isKind(doc, row, "int") || isKind(doc, row, "float"); },
		render(doc, row, ctx) {
			return `<span class="n pill c-lit" data-uid="${doc.uid(row)}" data-view="number"><span class="a num scrub own" data-edit data-view="number" data-uid="${doc.uid(row)}" title="drag to change · shift-drag to move · double click to type">${ctx.esc(doc.atom(row))}</span></span>`;
		},
		handle(type, event, element, ctx) {
			if (type !== "pointerdown" || event.shiftKey || event.button !== 0 || !element.classList.contains("scrub")) return false;
			const doc = ctx.doc;
			const uid = ctx.uid;
			const isFloat = isKind(doc, ctx.row, "float");
			const start = parseFloat(doc.atom(ctx.row)) || 0;
			const originX = event.clientX;
			let moved = false;
			const move = (next) => {
				const steps = Math.round((next.clientX - originX) / 4);
				if (!moved && Math.abs(next.clientX - originX) < 4) return;
				moved = true;
				const value = isFloat ? (start + steps * 0.1).toFixed(1) : String(Math.round(start + steps));
				if (value !== doc.atom(doc.rowOfUid(uid))) ctx.apply(() => doc.setAtom(uid, value), true);
			};
			const done = () => { removeEventListener("pointermove", move); removeEventListener("pointerup", done); };
			addEventListener("pointermove", move);
			addEventListener("pointerup", done);
			return true;
		},
	});

	// true and false as a switch
	register({
		name: "bool",
		match(doc, row) { return isKind(doc, row, "id") && (doc.atom(row) === "true" || doc.atom(row) === "false"); },
		render(doc, row) {
			const on = doc.atom(row) === "true";
			return `<span class="n pill c-name" data-uid="${doc.uid(row)}" data-view="bool"><span class="switch own ${on ? "on" : ""}" data-view="bool" data-uid="${doc.uid(row)}" title="${on ? "true" : "false"}"></span>${on ? "true" : "false"}</span>`;
		},
		handle(type, event, element, ctx) {
			if (type !== "click" || !element.classList.contains("switch")) return false;
			ctx.apply(() => ctx.doc.setAtom(ctx.uid, ctx.doc.atom(ctx.row) === "true" ? "false" : "true"));
			return true;
		},
	});

	root.FuncViews = { register, find, named, views, label, category, TEMPLATES, VERTICAL, LINE_KINDS, child, items };
})(typeof window !== "undefined" ? window : globalThis);
