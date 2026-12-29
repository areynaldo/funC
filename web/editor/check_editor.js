// The editor's document API through wasm, without a page: open a program, read its tree, change it, switch views.
//   node web/editor/check_editor.js <folder with func.wasm>
// A failed check exits with 1.
const fs = require("fs");
const path = require("path");
const dir = (process.argv[2] || "web") + "/";
global.window = global;
eval(fs.readFileSync(path.resolve(__dirname, "../func.js"), "utf8"));
eval(fs.readFileSync(path.resolve(__dirname, "core.js"), "utf8"));

let failed = 0;
const check = (name, ok, detail) => {
	if (!ok) { failed++; console.log("FAIL", name, detail === undefined ? "" : JSON.stringify(detail)); }
	else console.log("ok  ", name);
};

(async () => {
	global.fetch = async () => ({ arrayBuffer: async () => fs.readFileSync(dir + "func.wasm") });
	global.WebAssembly.instantiateStreaming = undefined;
	const doc = await FuncDoc.load("x");
	const kinds = doc.schema.byName;

	const program = `package main

Point :: struct {
	x: i32,
	y: i32,
}

add :: proc(a: i32, b: i32) -> i32 {
	total := a + b
	if total > 10 {
		return total
	}
	return 0
}
`;
	check("opens odin text", doc.open(program, "odin") === 0, doc.problems);
	check("tree has nodes", doc.n > 20, doc.n);
	check("root is a file", doc.kindName(0) === "file");
	const declarations = doc.children[0];
	check("two declarations", declarations.length === 2, declarations.length);
	check("function name", doc.atom(declarations[1]) === "add", doc.atom(declarations[1]));
	check("types are found", doc.problems.length === 0, doc.problems);

	// a node finds itself from a byte offset
	const offset = doc.byteOfIndex(program.indexOf("total > 10"));
	const found = doc.nodeAt(offset);
	check("nodeAt finds the comparison", doc.kindName(found) === "id" || doc.kindName(found) === "gt", doc.kindName(found));
	check("type of an expression", ["bool", "i32"].includes(doc.typeOf(doc.parent(found) >= 0 && doc.kindName(found) === "id" ? doc.parent(found) : found)), doc.typeOf(found));

	// move the first statement of the body below the `if`
	const body = doc.children[declarations[1]].find((row) => doc.kindName(row) === "block");
	const statements = doc.children[body];
	const total = statements[0], ifStatement = statements[1];
	const bodyUid = doc.uid(body);
	const totalUid = doc.uid(total);
	const statementsField = doc.field(statements[0]);
	check("moves a statement past the next", doc.move(totalUid, bodyUid, statementsField, 2) === 0);
	const after = doc.rowOfUid(totalUid);
	check("the moved node keeps its uid", after >= 0);
	check("it is now second", doc.item(after) === 1, doc.item(after));
	check("text changed", doc.text.indexOf("if total") < doc.text.indexOf("total :="), doc.text);
	check("undo restores", doc.undo() && doc.text.indexOf("total :=") < doc.text.indexOf("if total"));
	check("redo reapplies", doc.redo() && doc.text.indexOf("if total") < doc.text.indexOf("total :="));
	doc.undo();

	// a node can't go inside itself, and a statement can't be a parameter
	const ifUid = doc.uid(doc.children[doc.children[declarations[1]].find((row) => doc.kindName(row) === "block")][1]);
	const ifRow = doc.rowOfUid(ifUid);
	const thenBlock = doc.children[ifRow].find((row) => doc.kindName(row) === "block");
	check("not inside itself", doc.move(ifUid, doc.uid(thenBlock), 0, 0) === 3);
	check("not where it does not belong", doc.move(ifUid, doc.uid(0), 1, 0) !== 0);

	// insert a statement made of holes, then fill the hole by text
	const insertedBefore = doc.n;
	const bodyRow = doc.children[doc.rowOfUid(doc.uid(declarations[1]))].find((row) => doc.kindName(row) === "block");
	check("inserts a while", doc.insert(kinds.while, doc.uid(bodyRow), 0, 0) === 0);
	check("it prints with a hole", /for _hole/.test(doc.text), doc.text);
	check("the program still reads", doc.syntaxErrors === 0, doc.problems);
	check("the hole is an error for the checker", doc.problems.some((p) => p.severity === 1), doc.problems);
	check("grew", doc.n > insertedBefore);

	// delete and rename
	const hole = [...Array(doc.n).keys()].find((row) => doc.isHole(row));
	check("a hole is found", hole !== undefined);
	check("rename a parameter", doc.setAtom(doc.uid(doc.children[doc.children[0][1]].find((row) => doc.kindName(row) === "param")), "left") === 0 && /left/.test(doc.text));
	check("delete a statement", doc.remove(doc.uid(doc.children[bodyRow][0])) === 0 && !/for _hole/.test(doc.text), doc.text);

	// duplicate
	const struct = doc.children[0][0];
	const field = doc.children[struct].find((row) => doc.kindName(row) === "param");
	check("duplicates a field", doc.duplicate(doc.uid(field)) === 0 && doc.children[doc.rowOfUid(doc.uid(struct))].length >= 0);

	// dropping a value on an occupied slot swaps the two when the old one fits where the new one came from
	doc.open("package main\nmain :: proc() {\n\ta := 1\n\tb := 2\n\tc := a < b\n}\n", "odin");
	const less = [...Array(doc.n).keys()].find((row) => doc.kindName(row) === "lt");
	const [left, right] = doc.children[less];
	check("drop on an occupied slot swaps", doc.move(doc.uid(right), doc.uid(less), doc.field(left), 0) === 0 && /b < a/.test(doc.text), doc.text);
	const typedLess = [...Array(doc.n).keys()].find((row) => doc.kindName(row) === "lt");
	const kept = doc.children[typedLess].map((row) => doc.atom(row)).join(",");
	check("both operands are still there", kept === "b,a", kept);
	// a value taken out of a required slot leaves a hole, and the checker says so
	const operand = doc.children[typedLess][0];
	check("delete leaves a hole", doc.remove(doc.uid(operand)) === 0 && /_hole < a/.test(doc.text), doc.text);
	check("the hole is a problem", doc.problems.some((problem) => problem.severity === 1), doc.problems);

	// every view reads and prints the same tree
	const names = ["func", "rust", "lua", "python", "go", "odin", "c", "haskell", "lisp", "gdscript"];
	const canonical = (() => { doc.setView("func"); return doc.text; })();
	for (const name of names) {
		const code = doc.setView(name);
		const back = doc.setView("func");
		check("switches to " + name + " and back", code === 0 && back === 0 && doc.text === canonical, [code, back]);
	}

	// a program with a mistake still opens, and says where
	check("broken text opens with errors", doc.open("package main\nmain :: proc( {", "odin") > 0, doc.problems);
	check("edits wait for a clean program", doc.remove(1) === 5);
	check("it reports a position", doc.problems.length > 0 && doc.problems[0].severity === 0, doc.problems);

	// non-ASCII text keeps byte and character positions apart
	doc.open("package main\nmain :: proc() {\n\tname := \"héllo\"\n\tcount := 1\n}\n", "odin");
	const countRow = [...Array(doc.n).keys()].find((row) => doc.kindName(row) === "var" && doc.atom(row) === "count");
	check("positions after non-ASCII", countRow !== undefined && doc.text.slice(doc.indexOfByte(doc.start(countRow))).startsWith("count"), countRow);

	console.log(failed ? `${failed} failed` : "all passed");
	process.exit(failed ? 1 : 0);
})();
