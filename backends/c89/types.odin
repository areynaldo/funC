// The C spelling of funC types, and the typedefs and generated functions that go with them.
// A typedef is written the first time its type is asked for, after the types it's made of,
// so the order C needs comes out without sorting anything.
package c89

import "core:fmt"
import "core:strings"

import "../../lang"

// funC ints are at least 32 bits; C89 only promises that for long
C_PRIMITIVES := #partial [lang.Type_Kind]string {
	.Invalid = "int ",
	.None    = "void ",
	.Nil     = "void *",
	.Bool    = "int ",
	.I8      = "signed char ",
	.I16     = "short ",
	.I32     = "funC_i32 ",
	.I64     = "funC_i64 ",
	.U8      = "unsigned char ",
	.U16     = "unsigned short ",
	.U32     = "funC_u32 ",
	.U64     = "funC_u64 ",
	.F32     = "float ",
	.F64     = "double ",
	.String  = "funC_String ",
	.CString = "const char *",
	.RawPtr  = "void *",
	.Allocator = "funC_Allocator ",
	.Context = "funC_Context ",
	.Bit_Set = "unsigned long ", // bit n is the enum member with value n
}

// "long ", "Point *", "const char **": ends so that a name can follow
c_type :: proc(generator: ^Generator, type: lang.Type) -> string {
	if int(type) < len(generator.c_types) && generator.c_types[type] != "" do return generator.c_types[type]
	return remember(&generator.c_types, int(type), c_type_uncached(generator, type))
}

c_type_uncached :: proc(generator: ^Generator, type: lang.Type) -> string {
	entry := generator.tree.type_entries[type]
	#partial switch entry.kind {
	case .Allocator, .Context, .String, .I64, .U64, .I32, .U32:
		define_type(generator, type)
	case .Array, .Soa_Array, .Slice, .Dynamic_Array, .Map, .Procedure, .Tuple, .Struct, .Union, .Enum:
		define_type(generator, type)
		return temporary(generator, "%s ", mangled_name(generator, type))
	case .Pointer:
		// a pointer to a struct needs only its name, which is declared before anything else:
		// that is what lets two structs point at each other
		if element := lang.type_kind(generator.tree, entry.element); element == .Struct || element == .Union {
			return temporary(generator, "%s *", mangled_name(generator, entry.element))
		}
		return pointer_to(generator, c_type(generator, entry.element))
	case .Distinct:
		// a foreign handle (`typedef struct VkInstance_T *VkInstance`) is written by the name the header gives it
		if .Foreign in generator.tree.nodes[entry.declaration].flags do return temporary(generator, "%s ", c_name(generator, generator.tree.nodes[entry.declaration].atom))
		return c_type(generator, entry.element)
	}
	return C_PRIMITIVES[entry.kind]
}

pointer_to :: proc(generator: ^Generator, base: string) -> string {
	trimmed := strings.trim_right(base, " ")
	return temporary(generator, strings.has_suffix(trimmed, "*") ? "%s*" : "%s *", trimmed)
}

// the type's name without the space after it: `Point`, `long`
c_type_name :: proc(generator: ^Generator, type: lang.Type) -> string {
	return strings.trim_right(c_type(generator, type), " ")
}

// a name that is the same for the same type and different for different ones: `Array_4_int`, `Slice_Point`
mangled_name :: proc(generator: ^Generator, type: lang.Type) -> string {
	if int(type) < len(generator.mangled_names) && generator.mangled_names[type] != "" do return generator.mangled_names[type]
	return remember(&generator.mangled_names, int(type), mangled_name_uncached(generator, type))
}

mangled_name_uncached :: proc(generator: ^Generator, type: lang.Type) -> string {
	tree := generator.tree
	entry := tree.type_entries[type]
	#partial switch entry.kind {
	case .Array:      return temporary(generator, "Array_%d_%s", entry.count, mangled_name(generator, entry.element))
	case .Soa_Array:  return temporary(generator, "Soa_%d_%s", entry.count, mangled_name(generator, entry.element))
	case .Slice:      return temporary(generator, "Slice_%s", mangled_name(generator, entry.element))
	case .Map:        return temporary(generator, "Map_%s_%s", mangled_name(generator, lang.Type(entry.count)), mangled_name(generator, entry.element))
	case .Tuple:
		builder := strings.builder_make(generator.temporary)
		strings.write_string(&builder, "Tuple")
		for member in lang.procedure_parameters(tree, type) do fmt.sbprintf(&builder, "_%s", mangled_name(generator, member))
		return strings.to_string(builder)
	case .Dynamic_Array: return temporary(generator, "Dynamic_%s", mangled_name(generator, entry.element))
	case .Pointer:    return temporary(generator, "Pointer_%s", mangled_name(generator, entry.element))
	case .Procedure:
		builder := strings.builder_make(generator.temporary)
		strings.write_string(&builder, "Procedure")
		for parameter in lang.procedure_parameters(tree, type) do fmt.sbprintf(&builder, "_%s", mangled_name(generator, parameter))
		fmt.sbprintf(&builder, "_to_%s", mangled_name(generator, entry.element))
		return strings.to_string(builder)
	case .Struct, .Union, .Enum, .Bit_Set, .Distinct:
		return declaration_name(generator, entry.declaration)
	case .Invalid, .None, .Nil:
		return strings.to_lower(fmt.tprint(entry.kind), generator.temporary)
	}
	return lang.PRIMITIVE_NAMES[entry.kind]
}

// writes the typedef of an array, slice, procedure, struct, union or enum, once
define_type :: proc(generator: ^Generator, type: lang.Type) {
	tree := generator.tree
	entry := tree.type_entries[type]
	#partial switch entry.kind {
	case .Array, .Soa_Array, .Slice, .Dynamic_Array, .Map, .Procedure, .Tuple, .Struct, .Union, .Enum, .Allocator, .Context, .String, .I64, .U64, .I32, .U32:
	case:
		return
	}
	if generator.defined_types[type] do return
	generator.defined_types[type] = true
	name := mangled_name(generator, type)
	out := &generator.type_definitions
	#partial switch entry.kind {
	case .Array:
		fmt.sbprintf(out, "typedef struct {{ %sdata[%d]; }} %s;\n", c_type(generator, entry.element), entry.count, name)
	case .Soa_Array:
		body := strings.builder_make(generator.temporary)
		for field in lang.type_members(tree, lang.underlying(tree, entry.element)) {
			fmt.sbprintf(&body, " %s%s[%d];", c_type(generator, tree.types[field]), c_name(generator, tree.nodes[field].atom), entry.count)
		}
		fmt.sbprintf(out, "typedef struct {{%s }} %s;\n", strings.to_string(body), name)
	case .Slice:
		fmt.sbprintf(out, "typedef struct {{ %sdata; long length; }} %s;\n", pointer_to(generator, c_type(generator, entry.element)), name)
	case .Dynamic_Array:
		c_type(generator, lang.TYPE_ALLOCATOR) // its typedef comes first
		// what a slice has, then how much room there is and where more comes from; all zero is an empty array
		fmt.sbprintf(out, "typedef struct {{ %sdata; long length; long capacity; funC_Allocator allocator; }} %s;\n", pointer_to(generator, c_type(generator, entry.element)), name)
	case .Map:
		c_type(generator, lang.TYPE_ALLOCATOR)
		// three arrays and how many slots are taken: `state` is 0 for a free slot, 1 for a key, 2 for one that was removed
		fmt.sbprintf(out, "typedef struct {{ %skeys; %svalues; unsigned char *state; long length; long used; long capacity; funC_Allocator allocator; }} %s;\n",
			pointer_to_text(c_type(generator, lang.Type(entry.count))), pointer_to_text(c_type(generator, entry.element)), name)
	case .String:
		// what Odin's string is: where the bytes are and how many. They need no 0 after them
		strings.write_string(out, "typedef struct {\n    const char *data;\n    long length;\n} funC_String;\n")
	case .I32, .U32:
		// exactly 32 bits, where `long` is 64 (Linux, macOS) and where it is 32 (Windows): int is 32 on both
		strings.write_string(out, "#include <limits.h>\n#if UINT_MAX == 0xFFFFFFFFUL\ntypedef int funC_i32;\ntypedef unsigned int funC_u32;\n#else\ntypedef long funC_i32;\ntypedef unsigned long funC_u32;\n#endif\n")
		generator.defined_types[lang.Type(lang.Type_Kind.I32)] = true
		generator.defined_types[lang.Type(lang.Type_Kind.U32)] = true
	case .I64, .U64:
		// C89 has no 64-bit integer; compilers that are not strict about it have one
		strings.write_string(out, "#if defined(_MSC_VER)\ntypedef __int64 funC_i64;\ntypedef unsigned __int64 funC_u64;\n#elif defined(__GNUC__)\n__extension__ typedef long long funC_i64;\n__extension__ typedef unsigned long long funC_u64;\n#else\ntypedef long funC_i64;\ntypedef unsigned long funC_u64;\n#endif\n")
		generator.defined_types[lang.Type(lang.Type_Kind.I64)] = true
		generator.defined_types[lang.Type(lang.Type_Kind.U64)] = true
	case .Allocator:
		// `allocate` is null for the heap, so a zeroed allocator is the heap. An arena's `data` is its state
		strings.write_string(out, "typedef struct {\n    void *(*allocate)(void *data, unsigned long size);\n    void (*release)(void *data, void *memory);\n    void *data;\n} funC_Allocator;\n")
	case .Context:
		c_type(generator, lang.TYPE_ALLOCATOR) // its typedef comes first
		strings.write_string(out, "typedef struct {\n    funC_Allocator allocator;\n    void *user_ptr;\n} funC_Context;\n")
	case .Procedure:
		parameters := make([dynamic]string, generator.temporary)
		for parameter in lang.procedure_parameters(tree, type) do append(&parameters, c_type_name(generator, parameter))
		if len(parameters) == 0 do append(&parameters, "void")
		fmt.sbprintf(out, "typedef %s(*%s)(%s);\n", c_type(generator, entry.element), name, strings.join(parameters[:], ", ", generator.temporary))
	case .Tuple:
		// a struct of the results, in order: f0, f1, ...
		body := strings.builder_make(generator.temporary)
		for member, index in lang.procedure_parameters(tree, type) do fmt.sbprintf(&body, " %sf%d;", c_type(generator, member), index)
		fmt.sbprintf(out, "typedef struct {{%s }} %s;\n", strings.to_string(body), name)
	case .Struct:
		if .Foreign in tree.nodes[entry.declaration].flags do return // the header has it
		// what a field holds is defined before the struct, so ask for the types first
		body := strings.builder_make(generator.temporary)
		for field in lang.type_members(tree, type) {
			fmt.sbprintf(&body, "    %s%s;\n", c_type(generator, tree.types[field]), c_name(generator, tree.nodes[field].atom))
		}
		if strings.builder_len(body) == 0 do strings.write_string(&body, "    char unused;\n")
		fmt.sbprintf(out, "struct %s {{\n%s}};\n", name, strings.to_string(body))
	case .Union:
		// tag 0 is nil, tag n is the n-th variant
		body := strings.builder_make(generator.temporary)
		for variant, index in lang.type_members(tree, type) {
			fmt.sbprintf(&body, "        %svariant_%d;\n", c_type(generator, tree.types[variant]), index)
		}
		variants := strings.builder_len(body) > 0 ? fmt.tprintf("    union {{\n%s    }} data;\n", strings.to_string(body)) : ""
		fmt.sbprintf(out, "struct %s {{\n    long tag;\n%s}};\n", name, variants)
	case .Enum:
		members := lang.type_members(tree, type)
		if len(members) == 0 {
			fmt.sbprintf(out, "typedef int %s;\n", name)
			return
		}
		fmt.sbprintf(out, "typedef enum {{\n")
		for member, index in members {
			explicit := ""
			if value := lang.Node_Id(tree.nodes[member].slots[0]); value != 0 {
				text, _ := constant(generator, value, 0, bare = true)
				explicit = temporary(generator, " = %s", text)
			}
			fmt.sbprintf(out, "    %s_%s%s%s\n", name, c_name(generator, tree.nodes[member].atom), explicit, index + 1 < len(members) ? "," : "")
		}
		fmt.sbprintf(out, "}} %s;\n", name)
	}
}

// ---- generated functions ----

// writes `text` as a function once, under `name`; returns the name
helper :: proc(generator: ^Generator, name: string, text: string) -> string {
	if !generator.defined_helpers[name] {
		generator.defined_helpers[name] = true
		strings.write_string(&generator.helper_definitions, text)
	}
	return name
}

// `funC_check_index(i, length)`: i, or the end of the program with a message
check_index_helper :: proc(generator: ^Generator) -> string {
	generator.uses_standard_library = true
	return helper(generator, "funC_check_index", `static long funC_check_index(long index, long length)
{
    if (index < 0 || index >= length) {
        fprintf(stderr, "funC: index %ld is out of range 0..<%ld\n", index, length);
        exit(1);
    }
    return index;
}
`)
}

// `funC_allocate(allocator, size)`: zeroed memory from the allocator, or the end of the program
allocate_helper :: proc(generator: ^Generator) -> string {
	generator.uses_standard_library = true
	define_type(generator, lang.TYPE_ALLOCATOR)
	return helper(generator, "funC_allocate", `static void *funC_allocate(funC_Allocator allocator, unsigned long size)
{
    void *memory;
    if (size == 0) size = 1;
    memory = allocator.allocate != NULL ? allocator.allocate(allocator.data, size) : calloc(1, size);
    if (memory == NULL) {
        fprintf(stderr, "funC: out of memory\n");
        exit(1);
    }
    return memory;
}
`)
}

// `funC_release(allocator, memory)`: gives memory back; an arena takes it all back at once instead
release_helper :: proc(generator: ^Generator) -> string {
	generator.uses_standard_library = true
	define_type(generator, lang.TYPE_ALLOCATOR)
	return helper(generator, "funC_release", `static void funC_release(funC_Allocator allocator, void *memory)
{
    if (allocator.allocate == NULL) free(memory);
    else if (allocator.release != NULL) allocator.release(allocator.data, memory);
}
`)
}

// The heap, asked for by name. It is not the zero allocator: a zero one is "whatever `context.allocator` is", so a
// dynamic array that was never given one adopts the context's when it first grows, and `heap_allocator()` stays the heap
heap_allocator_helper :: proc(generator: ^Generator) -> string {
	define_type(generator, lang.TYPE_ALLOCATOR)
	generator.uses_standard_library = true
	return helper(generator, "funC_heap_allocator", `static void *funC_heap_allocate(void *data, unsigned long size)
{
    (void)data;
    return calloc(1, size > 0 ? size : 1);
}

static void funC_heap_release(void *data, void *memory)
{
    (void)data;
    free(memory);
}

static funC_Allocator funC_heap_allocator(void)
{
    funC_Allocator result;
    result.allocate = funC_heap_allocate;
    result.release = funC_heap_release;
    result.data = NULL;
    return result;
}
`)
}

// `funC_context`: what `context` is, one for the program, zero until something sets it. Its allocator being zero means
// the heap. A block that assigns to it puts the old value back when it ends (see context_assignment)
context_variable :: proc(generator: ^Generator) -> string {
	define_type(generator, lang.TYPE_CONTEXT)
	return helper(generator, "funC_context", "static funC_Context funC_context;\n")
}

// the allocator `new`, `make` and the rest use when they're given none
default_allocator :: proc(generator: ^Generator) -> string {
	return temporary(generator, "%s.allocator", context_variable(generator))
}

// An arena is one block that allocations are cut from, one after the other. Nothing is given back
// until `arena_reset` or `arena_destroy`; a full arena ends the program, like running out of memory
arena_allocate_helper :: proc(generator: ^Generator) -> string {
	generator.uses_standard_library = true
	return helper(generator, "funC_arena_allocate", `typedef struct {
    unsigned char *base;
    unsigned long used;
    unsigned long capacity;
} funC_Arena;

static void *funC_arena_allocate(void *data, unsigned long size)
{
    funC_Arena *arena = (funC_Arena *)data;
    unsigned long start = (arena->used + 15UL) / 16UL * 16UL;
    unsigned char *memory;
    unsigned long index;
    if (start > arena->capacity || size > arena->capacity - start) {
        fprintf(stderr, "funC: the arena is full (%lu bytes)\n", arena->capacity);
        exit(1);
    }
    memory = arena->base + start;
    for (index = 0; index < size; index++) memory[index] = 0;
    arena->used = start + size;
    return memory;
}
`)
}

arena_allocator_helper :: proc(generator: ^Generator) -> string {
	allocate, arena := allocate_helper(generator), arena_allocate_helper(generator)
	heap := heap_allocator_helper(generator)
	return helper(generator, "funC_arena_allocator", temporary(generator, `static funC_Allocator funC_arena_allocator(long capacity)
{{
    funC_Allocator result;
    funC_Arena *arena = (funC_Arena *)%s(%s(), sizeof(funC_Arena));
    arena->capacity = (unsigned long)(capacity > 0 ? capacity : 0);
    arena->base = (unsigned char *)%s(%s(), arena->capacity);
    result.allocate = %s;
    result.release = NULL;
    result.data = arena;
    return result;
}}
`, allocate, heap, allocate, heap, arena))
}

// `funC_arena_reset(allocator)` and `funC_arena_destroy(allocator)`; only an arena is accepted
arena_function_helper :: proc(generator: ^Generator, name: string, body: string) -> string {
	arena := arena_allocate_helper(generator)
	return helper(generator, name, temporary(generator, `static void %s(funC_Allocator allocator)
{{
    funC_Arena *arena = (funC_Arena *)allocator.data;
    if (allocator.allocate != %s) {{
        fprintf(stderr, "funC: %s needs an arena\n");
        exit(1);
    }}
%s}}
`, name, arena, name, body))
}

// `funC_at_Slice_int(slice, i)`: a pointer to a checked element of a slice
slice_element_helper :: proc(generator: ^Generator, slice: lang.Type) -> string {
	name := temporary(generator, "funC_at_%s", mangled_name(generator, slice))
	element := lang.type_element(generator.tree, slice)
	check := check_index_helper(generator)
	return helper(generator, name, temporary(generator, "static %s%s(%s slice, long index)\n{{\n    return &slice.data[%s(index, slice.length)];\n}}\n", pointer_to(generator, c_type(generator, element)), name, c_type_name(generator, slice), check))
}

// `funC_slice_Slice_int(data, length, low, high, to_end)`: the part of an array that a slice covers, checked
slice_of_helper :: proc(generator: ^Generator, slice: lang.Type) -> string {
	name := temporary(generator, "funC_slice_%s", mangled_name(generator, slice))
	element := lang.type_element(generator.tree, slice)
	generator.uses_standard_library = true
	return helper(generator, name, temporary(generator, `static %s %s(%sdata, long length, long low, long high, int to_end)
{{
    %s result;
    if (to_end) high = length;
    if (low < 0 || low > high || high > length) {{
        fprintf(stderr, "funC: slice %%ld:%%ld is out of range 0..%%ld\n", low, high, length);
        exit(1);
    }}
    result.data = low > 0 ? data + low : data;
    result.length = high - low;
    return result;
}}
`, c_type_name(generator, slice), name, pointer_to(generator, c_type(generator, element)), c_type_name(generator, slice)))
}

// `funC_make_Slice_int(length, allocator)`: a slice over new zeroed memory
make_slice_helper :: proc(generator: ^Generator, slice: lang.Type) -> string {
	name := temporary(generator, "funC_make_%s", mangled_name(generator, slice))
	element := lang.type_element(generator.tree, slice)
	allocate := allocate_helper(generator)
	return helper(generator, name, temporary(generator, `static %s %s(long length, funC_Allocator allocator)
{{
    %s result;
    result.length = length > 0 ? length : 0;
    result.data = (%s)%s(allocator, (unsigned long)result.length * sizeof(%s));
    return result;
}}
`, c_type_name(generator, slice), name, c_type_name(generator, slice), pointer_to(generator, c_type(generator, element)), allocate, c_type_name(generator, element)))
}

// `funC_reserve_Dynamic_int(&items, capacity)`: room for that many, moving what's there
reserve_helper :: proc(generator: ^Generator, array: lang.Type) -> string {
	name := temporary(generator, "funC_reserve_%s", mangled_name(generator, array))
	element := lang.type_element(generator.tree, array)
	allocate, release := allocate_helper(generator), release_helper(generator)
	context_variable(generator)
	generator.uses_string = true
	return helper(generator, name, temporary(generator, `static void %s(%s *items, long capacity)
{{
    %sdata;
    if (capacity <= items->capacity) return;
    if (items->allocator.allocate == NULL && items->data == NULL) items->allocator = funC_context.allocator;
    data = (%s)%s(items->allocator, (unsigned long)capacity * sizeof(%s));
    if (items->length > 0) memcpy(data, items->data, (unsigned long)items->length * sizeof(%s));
    if (items->data != NULL) %s(items->allocator, items->data);
    items->data = data;
    items->capacity = capacity;
}}
`, name, c_type_name(generator, array), pointer_to(generator, c_type(generator, element)), pointer_to(generator, c_type(generator, element)), allocate,
		c_type_name(generator, element), c_type_name(generator, element), release))
}

// `funC_append_Dynamic_int(&items, value)`: grows the array by doubling when it's full
append_helper :: proc(generator: ^Generator, array: lang.Type) -> string {
	name := temporary(generator, "funC_append_%s", mangled_name(generator, array))
	element := lang.type_element(generator.tree, array)
	reserve := reserve_helper(generator, array)
	return helper(generator, name, temporary(generator, `static void %s(%s *items, %svalue)
{{
    if (items->length == items->capacity) %s(items, items->capacity < 4 ? 4 : items->capacity * 2);
    items->data[items->length] = value;
    items->length++;
}}
`, name, c_type_name(generator, array), c_type(generator, element), reserve))
}

// `funC_resize_Dynamic_int(&items, length)`: the new length, with room for it; what's added is zero
resize_helper :: proc(generator: ^Generator, array: lang.Type) -> string {
	name := temporary(generator, "funC_resize_%s", mangled_name(generator, array))
	element := lang.type_element(generator.tree, array)
	reserve := reserve_helper(generator, array)
	generator.uses_string = true
	return helper(generator, name, temporary(generator, `static void %s(%s *items, long length)
{{
    if (length < 0) length = 0;
    %s(items, length);
    if (length > items->length) memset(items->data + items->length, 0, (unsigned long)(length - items->length) * sizeof(%s));
    items->length = length;
}}
`, name, c_type_name(generator, array), reserve, c_type_name(generator, element)))
}

// `funC_inject_Dynamic_int(&items, index, value)`: put a value at an index (0 to length), moving the rest up
inject_helper :: proc(generator: ^Generator, array: lang.Type) -> string {
	name := temporary(generator, "funC_inject_%s", mangled_name(generator, array))
	element := lang.type_element(generator.tree, array)
	appender := append_helper(generator, array)
	generator.uses_string = true
	generator.uses_standard_library = true
	return helper(generator, name, temporary(generator, `static void %s(%s *items, long index, %svalue)
{{
    if (index < 0 || index > items->length) {{
        fprintf(stderr, "funC: inject_at index %%ld is out of range\n", index);
        exit(1);
    }}
    %s(items, value);
    memmove(items->data + index + 1, items->data + index, (unsigned long)(items->length - 1 - index) * sizeof(%s));
    items->data[index] = value;
}}
`, name, c_type_name(generator, array), c_type(generator, element), appender, c_type_name(generator, element)))
}

// `funC_remove_Dynamic_int(&items, index)`: take out the element at an index, closing the gap
// (or filling it with the last element when order doesn't matter)
remove_helper :: proc(generator: ^Generator, array: lang.Type, ordered: bool) -> string {
	name := temporary(generator, "funC_%s_%s", ordered ? "ordered_remove" : "unordered_remove", mangled_name(generator, array))
	element := lang.type_element(generator.tree, array)
	generator.uses_string = true
	generator.uses_standard_library = true
	closing := ordered ? temporary(generator, "memmove(items->data + index, items->data + index + 1, (unsigned long)(items->length - 1 - index) * sizeof(%s));", c_type_name(generator, element)) : "items->data[index] = items->data[items->length - 1];"
	return helper(generator, name, temporary(generator, `static void %s(%s *items, long index)
{{
    if (index < 0 || index >= items->length) {{
        fprintf(stderr, "funC: remove index %%ld is out of range\n", index);
        exit(1);
    }}
    %s
    items->length--;
}}
`, name, c_type_name(generator, array), closing))
}

// `funC_pop_Dynamic_int(&items)`: the last element, which leaves the array
pop_helper :: proc(generator: ^Generator, array: lang.Type) -> string {
	name := temporary(generator, "funC_pop_%s", mangled_name(generator, array))
	element := lang.type_element(generator.tree, array)
	generator.uses_standard_library = true
	return helper(generator, name, temporary(generator, `static %s%s(%s *items)
{{
    if (items->length == 0) {{
        fprintf(stderr, "funC: pop from an empty dynamic array\n");
        exit(1);
    }}
    items->length--;
    return items->data[items->length];
}}
`, c_type(generator, element), name, c_type_name(generator, array)))
}

// `funC_make_Dynamic_int(capacity, allocator)`: an empty dynamic array with room for `capacity`
make_dynamic_helper :: proc(generator: ^Generator, array: lang.Type) -> string {
	name := temporary(generator, "funC_make_%s", mangled_name(generator, array))
	reserve := reserve_helper(generator, array)
	return helper(generator, name, temporary(generator, `static %s %s(long capacity, funC_Allocator allocator)
{{
    %s result;
    result.data = NULL;
    result.length = 0;
    result.capacity = 0;
    result.allocator = allocator;
    %s(&result, capacity);
    return result;
}}
`, c_type_name(generator, array), name, c_type_name(generator, array), reserve))
}

// `funC_make_Point_2(x, y)`: the value of `Point{x, y}`. What isn't given is zero.
// `fields` says which field of a struct each value sets (the helper for `Point{y = 1}` is its own)
literal_helper :: proc(generator: ^Generator, type: lang.Type, fields: []int) -> string {
	tree := generator.tree
	count := len(fields)
	underlying := lang.underlying(tree, type)
	entry := tree.type_entries[underlying]
	name := temporary(generator, "funC_make_%s_%d", mangled_name(generator, type), count)
	for field, index in fields do if field != index {
		for named in fields do name = temporary(generator, "%s_%d", name, named)
		break
	}
	parameters := make([dynamic]string, generator.temporary)
	assignments := strings.builder_make(generator.temporary)
	for index in 0 ..< count {
		if entry.kind == .Dynamic_Array {
			append(&parameters, temporary(generator, "%svalue_%d", c_type(generator, entry.element), index))
			fmt.sbprintf(&assignments, "    result.data[%d] = value_%d;\n", index, index)
		} else if entry.kind == .Struct {
			field := lang.type_members(tree, underlying)[fields[index]]
			append(&parameters, temporary(generator, "%svalue_%d", c_type(generator, tree.types[field]), index))
			fmt.sbprintf(&assignments, "    result.%s = value_%d;\n", c_name(generator, tree.nodes[field].atom), index)
		} else {
			append(&parameters, temporary(generator, "%svalue_%d", c_type(generator, entry.element), index))
			fmt.sbprintf(&assignments, "    result.data[%d] = value_%d;\n", index, index)
		}
	}
	if count == 0 do append(&parameters, "void")
	generator.uses_string = true
	if entry.kind == .Dynamic_Array && count > 0 {
		// room for exactly the elements, on the heap
		reserve := reserve_helper(generator, underlying)
		fmt.sbprintf(&assignments, "    result.length = %d;\n", count)
		return helper(generator, name, temporary(generator, "static %s %s(%s)\n{{\n    %s result;\n    memset(&result, 0, sizeof result);\n    %s(&result, %dL);\n%s    return result;\n}}\n",
			c_type_name(generator, type), name, strings.join(parameters[:], ", ", generator.temporary), c_type_name(generator, type), reserve, count, strings.to_string(assignments)))
	}
	return helper(generator, name, temporary(generator, "static %s %s(%s)\n{{\n    %s result;\n    memset(&result, 0, sizeof result);\n%s    return result;\n}}\n",
		c_type_name(generator, type), name, strings.join(parameters[:], ", ", generator.temporary), c_type_name(generator, type), strings.to_string(assignments)))
}

// `funC_wrap_Shape_1(circle)`: a union holding the first variant. Tag 0 is nil
wrap_helper :: proc(generator: ^Generator, union_type: lang.Type, tag: int) -> string {
	tree := generator.tree
	name := temporary(generator, "funC_wrap_%s_%d", mangled_name(generator, union_type), tag)
	generator.uses_string = true
	if tag == 0 {
		return helper(generator, name, temporary(generator, "static %s %s(void)\n{{\n    %s result;\n    memset(&result, 0, sizeof result);\n    return result;\n}}\n",
			c_type_name(generator, union_type), name, c_type_name(generator, union_type)))
	}
	variant := tree.types[lang.type_members(tree, union_type)[tag - 1]]
	return helper(generator, name, temporary(generator, "static %s %s(%svalue)\n{{\n    %s result;\n    memset(&result, 0, sizeof result);\n    result.tag = %d;\n    result.data.variant_%d = value;\n    return result;\n}}\n",
		c_type_name(generator, union_type), name, c_type(generator, variant), c_type_name(generator, union_type), tag, tag - 1))
}

// `funC_reslice_Dynamic_int(items, low, high, to_end)`: the part of a slice or dynamic array that a slice covers
reslice_helper :: proc(generator: ^Generator, slice, source: lang.Type) -> string {
	name := temporary(generator, "funC_reslice_%s", mangled_name(generator, source))
	cut := slice_of_helper(generator, slice)
	return helper(generator, name, temporary(generator, "static %s %s(%s items, long low, long high, int to_end)\n{{\n    return %s(items.data, items.length, low, high, to_end);\n}}\n",
		c_type_name(generator, slice), name, c_type_name(generator, source), cut))
}

// `funC_string("text", 4)`: a string value from a literal; the length is what the bytes come to
string_helper :: proc(generator: ^Generator) -> string {
	c_type(generator, lang.TYPE_STRING)
	return helper(generator, "funC_string", `static funC_String funC_string(const char *data, long length)
{
    funC_String result;
    result.data = data;
    result.length = length;
    return result;
}
`)
}

// `funC_string_compare(a, b)`: below 0, 0 or above 0, by bytes, a shorter one first when it's a start of the other
string_compare_helper :: proc(generator: ^Generator) -> string {
	c_type(generator, lang.TYPE_STRING)
	generator.uses_string = true
	return helper(generator, "funC_string_compare", `static int funC_string_compare(funC_String a, funC_String b)
{
    long shortest = a.length < b.length ? a.length : b.length;
    int order = shortest > 0 ? memcmp(a.data, b.data, (unsigned long)shortest) : 0;
    if (order != 0) return order;
    return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
}
`)
}

// `funC_substring(s, low, high, to_end)`: the bytes from low up to high, which share s's memory
substring_helper :: proc(generator: ^Generator) -> string {
	c_type(generator, lang.TYPE_STRING)
	generator.uses_standard_library = true
	return helper(generator, "funC_substring", `static funC_String funC_substring(funC_String text, long low, long high, int to_end)
{
    funC_String result;
    if (to_end) high = text.length;
    if (low < 0 || low > high || high > text.length) {
        fprintf(stderr, "funC: slice %ld:%ld is out of range 0..%ld\n", low, high, text.length);
        exit(1);
    }
    result.data = text.data + low;
    result.length = high - low;
    return result;
}
`)
}

// `funC_string_at(s, i)`: the byte at an index, checked
string_at_helper :: proc(generator: ^Generator) -> string {
	c_type(generator, lang.TYPE_STRING)
	check := check_index_helper(generator)
	return helper(generator, "funC_string_at", temporary(generator, `static unsigned char funC_string_at(funC_String text, long index)
{{
    return (unsigned char)text.data[%s(index, text.length)];
}}
`, check))
}

// `funC_print_string(s)`: the bytes, as they are
print_string_helper :: proc(generator: ^Generator) -> string {
	c_type(generator, lang.TYPE_STRING)
	return helper(generator, "funC_print_string", `static void funC_print_string(funC_String text)
{
    if (text.length > 0) fwrite(text.data, 1, (unsigned long)text.length, stdout);
}
`)
}

// `funC_print_i64(x)` and `funC_print_u64(x)`: printf has no portable way to print 64 bits in C89
print_64_helper :: proc(generator: ^Generator, signed: bool) -> string {
	c_type(generator, lang.Type(lang.Type_Kind.I64))
	helper(generator, "funC_print_u64", `static void funC_print_u64(funC_u64 value)
{
    char digits[24];
    int count = 0;
    if (value == 0) {
        putchar('0');
        return;
    }
    while (value > 0) {
        digits[count++] = (char)('0' + (int)(value % 10));
        value /= 10;
    }
    while (count > 0) putchar(digits[--count]);
}
`)
	if !signed do return "funC_print_u64"
	return helper(generator, "funC_print_i64", `static void funC_print_i64(funC_i64 value)
{
    if (value < 0) {
        putchar('-');
        funC_print_u64((funC_u64)0 - (funC_u64)value);
    } else {
        funC_print_u64((funC_u64)value);
    }
}
`)
}

// `funC_make_Tuple_long_bool(a, b)`: the struct of a procedure's results, filled in
tuple_helper :: proc(generator: ^Generator, type: lang.Type) -> string {
	name := mangled_name(generator, type)
	function := temporary(generator, "funC_make_%s", name)
	if generator.defined_helpers[function] do return function
	parameters := make([dynamic]string, generator.temporary)
	body := strings.builder_make(generator.temporary)
	for member, index in lang.procedure_parameters(generator.tree, type) {
		append(&parameters, temporary(generator, "%sresult%d", c_type(generator, member), index))
		fmt.sbprintf(&body, "    made.f%d = result%d;\n", index, index)
	}
	text := temporary(generator, "static %s %s(%s)\n{{\n    %s made;\n%s    return made;\n}}\n", c_type_name(generator, type), function, strings.join(parameters[:], ", ", generator.temporary), c_type_name(generator, type), strings.to_string(body))
	return helper(generator, function, text)
}

// "long *" from "long ": the type a pointer to it is written with, for a struct member
pointer_to_text :: proc(base: string) -> string {
	trimmed := strings.trim_right(base, " ")
	return strings.has_suffix(trimmed, "*") ? strings.concatenate({trimmed, "*"}, context.temp_allocator) : strings.concatenate({trimmed, " *"}, context.temp_allocator)
}
