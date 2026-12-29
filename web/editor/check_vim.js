// The vim engine against a plain string: keys in, text out. node web/editor/check_vim.js
global.window = global;
require("./vim.js");
const { Vim } = FuncVim;

let failed = 0;
function session(text, cursor = 0) {
	const host = {
		value: text, at: cursor, log: [], history: [], future: [], prompts: [],
		text() { return this.value; }, cursor() { return this.at; },
		set(next, at) { if (next !== this.value) this.history.push(this.value); this.value = next; this.at = at; },
		mode() {}, pending() {}, message() {}, selection() {}, reveal() {}, breakUndo() {},
		undo() { if (this.history.length) { this.future.push(this.value); this.value = this.history.pop(); } },
		redo() { if (this.future.length) { this.history.push(this.value); this.value = this.future.pop(); } },
		prompt(prefix, done) { this.prompts.push([prefix, done]); },
		ex(command) { this.log.push(command); },
	};
	const vim = new Vim(host);
	vim.start();
	const send = (keys) => {
		for (const token of keys.match(/<[^>]+>|./gs)) {
			const name = token.length > 1 ? token.slice(1, -1) : token;
			if (vim.state === "insert" && name !== "Esc") { host.set(host.value.slice(0, host.at) + token + host.value.slice(host.at), host.at + token.length); continue; }
			const event = name === "Esc" ? { key: "Escape" } : name.startsWith("C-") ? { key: name.slice(2), ctrlKey: true } : { key: name };
			vim.handle(event);
		}
		return host;
	};
	return { host, send, vim };
}
function expect(name, text, keys, want, cursor = 0, wantAt) {
	const { host, send } = session(text, cursor);
	send(keys);
	const ok = host.value === want && (wantAt === undefined || host.at === wantAt);
	if (!ok) { failed++; console.log("FAIL", name, JSON.stringify({ got: host.value, want, at: host.at, wantAt })); } else console.log("ok  ", name);
}

expect("dw", "hello world foo", "dw", "world foo");
expect("2dw", "a b c d", "2dw", "c d");
expect("dw on the last word keeps the line", "one two\nnext", "wdw", "one \nnext", 0);
expect("cw", "hello world", "cwX<Esc>", "X world");
expect("cc keeps indent", "\tif x {\n\ty\n}", "ccZ<Esc>", "\tZ\n\ty\n}");
expect("dd", "a\nb\nc", "jdd", "a\nc", 0);
expect("dd on the last line", "a\nb", "jdd", "a", 0);
expect("2dd", "a\nb\nc\nd", "2dd", "c\nd");
expect("x with count", "abcdef", "3x", "def");
expect("yyp", "a\nb", "yyp", "a\na\nb");
expect("yyP", "a\nb", "jyyP", "a\nb\nb");
expect("ddp swaps lines", "a\nb\nc", "ddp", "b\na\nc");
expect("o and dot", "x", "oy<Esc>.", "x\ny\ny");
expect("A", "ab\ncd", "AZ<Esc>", "abZ\ncd");
expect("I", "  ab", "IZ<Esc>", "  Zab");
expect("O", "\tab", "OZ<Esc>", "\tZ\n\tab");
expect("ggdG", "a\nb\nc", "jggdG", "");
expect("G and gg", "a\nb\nc", "Gx", "a\nb\n", 0);
expect("w b e", "ab cd ef", "wbwex", "ab c ef", 0);
expect("$ and 0", "abc", "$x0x", "b", 0);
expect("r", "abc", "rz", "zbc");
expect("J", "a\n   b", "J", "a b");
expect("p after charwise", "abc", "xp", "bac");
expect("u", "abc", "xu", "abc");
expect("visual d", "abcdef", "vlld", "def");
expect("visual line d", "a\nb\nc", "Vjd", "c");
expect("visual y p", "ab", "vy$p", "aba");
expect("di(", "f(a, b)", "fadi(", "f()", 0);
expect("ci quote", 'x = "hi" + 1', 'fhci"yo<Esc>', 'x = "yo" + 1', 0);
expect("diw", "one two three", "wdiw", "one  three", 0);
expect("daw", "one two three", "wdaw", "one three", 0);
expect("dt", "a(b)c", "dt)", ")c");
expect("df", "a,b,c", "df,", "b,c");
expect("percent", "(a (b) c)", "d%", "", 0);
expect("> indents", "a\nb", ">>", "\ta\nb");
expect("< outdents", "\ta\nb", "<<", "a\nb");
expect("tilde", "ab", "~~", "AB");

// the prompt-driven ones
{
	const { host, send, vim } = session("foo bar\nbaz foo", 0);
	send("/");
	host.prompts[0][1]("foo");
	if (host.at !== 12) { failed++; console.log("FAIL search jumps", host.at); } else console.log("ok   search jumps");
	send("n");
	if (host.at !== 0) { failed++; console.log("FAIL n wraps", host.at); } else console.log("ok   n wraps");
}
{
	const { host, send, vim } = session("a a a", 0);
	send(":");
	host.prompts[0][1]("%s/a/b/g");
	if (host.value !== "b b b") { failed++; console.log("FAIL substitute", host.value); } else console.log("ok   substitute");
	send(":");
	host.prompts[1][1]("view rust");
	if (host.log[0] !== "view rust") { failed++; console.log("FAIL ex passes on", host.log); } else console.log("ok   ex passes on");
}
console.log(failed ? failed + " failed" : "all passed");
process.exit(failed ? 1 : 0);
