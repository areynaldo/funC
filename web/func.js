// Loads func.wasm and wraps it: `await FuncLanguage.load(url)` gives { syntaxes(), convert(source, from, to) }.
// The module only needs two imports from the page (a way to write and random bytes), so there's no runtime to ship.
(function (root) {
	const encoder = new TextEncoder();
	const decoder = new TextDecoder();

	async function load(url) {
		let memory;
		let console_text = "";
		const env = {
			write(fd, pointer, length) {
				console_text += decoder.decode(new Uint8Array(memory.buffer, pointer, length));
				return length;
			},
			rand_bytes(pointer, length) {
				crypto.getRandomValues(new Uint8Array(memory.buffer, pointer, length));
			},
		};
		const response = await fetch(url);
		const { instance } = await WebAssembly.instantiateStreaming
			? await WebAssembly.instantiateStreaming(response, { odin_env: env }).catch(async () =>
					WebAssembly.instantiate(await (await fetch(url)).arrayBuffer(), { odin_env: env }))
			: await WebAssembly.instantiate(await response.arrayBuffer(), { odin_env: env });
		const wasm = instance.exports;
		memory = wasm.memory;
		wasm._start();

		const put = (text) => {
			const bytes = encoder.encode(text);
			const pointer = wasm.alloc(Math.max(bytes.length, 1));
			new Uint8Array(memory.buffer, pointer, bytes.length).set(bytes);
			return [pointer, bytes.length];
		};
		const read = (pointer, length) => (length ? decoder.decode(new Uint8Array(memory.buffer, pointer(), length)) : "");
		const answer = () => ({
			text: read(wasm.result_pointer, wasm.result_length()),
			problems: read(wasm.errors_pointer, wasm.errors_length()).split("\n").filter(Boolean),
		});

		return {
			// [{ name, title, extension }]
			syntaxes() {
				wasm.list_syntaxes();
				return answer()
					.text.split("\n")
					.filter(Boolean)
					.map((line) => {
						const [name, title, extension] = line.split("\t");
						return { name, title, extension };
					});
			},
			// `from` and `to` are view names; `to` can also be "c89" for the C89 the program compiles to
			convert(source, from, to) {
				const [a, al] = put(source);
				const [b, bl] = put(from);
				const [c, cl] = put(to);
				wasm.convert(a, al, b, bl, c, cl);
				wasm.dealloc(a);
				wasm.dealloc(b);
				wasm.dealloc(c);
				return answer();
			},
			log: () => console_text,
			// the raw module, for the editor: it reads the tables the module writes straight out of memory
			wasm,
			memory,
			put,
		};
	}

	root.FuncLanguage = { load };
})(typeof window !== "undefined" ? window : globalThis);
