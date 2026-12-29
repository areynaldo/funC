// How a node looks, apart from any syntax, and the custom views of the outline.
//
// A custom view is a plain object: it says which nodes it takes and gives their HTML. The program says which one to use, in its own
// metadata: `#view("table", "Waypoints") waypoints :: [..]{..}` in front of a declaration makes the outline show it as a table. The
// directive changes nothing in the program; every syntax prints it, so the choice travels with the code. Views only show.
//
//     FuncViews.register({
//         name: "table",
//         match(doc, row) { return doc.kindName(row) === "directive" && ... },
//         render(doc, row, ctx) { return `<div class="n" data-uid="${doc.uid(row)}">…</div>`; },
//     });
(function (root) {
	const views = [];

	function register(view) { views.push(view); return view; }
	function find(doc, row) { return views.find((view) => view.match(doc, row)) || null; }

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

	// ---- looking into the tree ----

	const child = (doc, row, name) => {
		const fields = doc.schema.kinds[doc.kind(row)].fields;
		return doc.children[row].find((kid) => fields[doc.field(kid)].name === name) ?? -1;
	};
	const items = (doc, row, name) => doc.children[row].filter((kid) => doc.schema.kinds[doc.kind(row)].fields[doc.field(kid)].name === name);
	const isKind = (doc, row, name) => row >= 0 && doc.kindName(row) === name;
	const sourceOf = (doc, row) => doc.text.slice(doc.indexOfByte(doc.start(row)), doc.indexOfByte(doc.end(row)));

	// the directives in front of a declaration, outermost first
	function directives(doc, row) {
		const found = [];
		for (let at = row; isKind(doc, at, "directive"); at = child(doc, at, "target")) {
			found.push({ row: at, name: doc.atom(at), arguments: items(doc, at, "arguments").map((argument) => doc.atom(argument)) });
		}
		return found;
	}
	// the first array literal of records inside a node
	function recordsIn(doc, row) {
		if (row < 0) return -1;
		if (isKind(doc, row, "literal")) {
			const rows = items(doc, row, "elements");
			if (rows.length >= 1 && rows.every((kid) => isKind(doc, kid, "literal"))) return row;
		}
		for (const kid of doc.children[row]) { const found = recordsIn(doc, kid); if (found >= 0) return found; }
		return -1;
	}

	// ---- built-in views ----

	// `#view("table")` in front of a declaration that holds an array of records: a row for each record, a column for each field
	register({
		name: "table",
		match(doc, row) {
			if (!isKind(doc, row, "directive")) return false;
			const mark = directives(doc, row).find((one) => one.name === "view" && one.arguments[0] === "table");
			return !!mark && recordsIn(doc, child(doc, mark.row, "target")) >= 0;
		},
		render(doc, row, ctx) {
			const mark = directives(doc, row).find((one) => one.name === "view");
			const declaration = doc.children[mark.row].length ? child(doc, mark.row, "target") : -1;
			const records = recordsIn(doc, declaration);
			const rows = items(doc, records, "elements");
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
			const head = columns.map((key) => `<th>${ctx.esc(key.startsWith("#") ? "" : key)}</th>`).join("");
			const body = rows.map((record, index) => {
				const cells = columns.map((key) => `<td>${cellsOf[index].has(key) ? ctx.esc(sourceOf(doc, cellsOf[index].get(key))) : ""}</td>`).join("");
				return `<tr class="n" data-uid="${doc.uid(record)}"><td class="num">${index + 1}</td>${cells}</tr>`;
			}).join("");
			const caption = mark.arguments[1] || doc.atom(declaration) || "";
			const meta = `#view(${mark.arguments.map((argument) => JSON.stringify(argument)).join(", ")})`;
			return `<div class="n card" data-uid="${doc.uid(row)}"><div class="own row"><span class="chip c-decl">table</span> <b>${ctx.esc(caption)}</b> <span class="meta" title="the metadata in the program that chose this view">${ctx.esc(meta)}</span></div>` +
				`<table class="tbl"><thead><tr><th></th>${head}</tr></thead><tbody>${body}</tbody></table></div>`;
		},
	});

	root.FuncViews = { register, find, label, category };
})(typeof window !== "undefined" ? window : globalThis);
