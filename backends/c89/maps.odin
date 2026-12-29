// Maps as C. A map is a struct of three arrays (keys, values and a state byte per slot) found by hashing:
// open addressing, linear probing, a power of two of slots, grown at three quarters full. All zero is an empty map
// that allocates from the heap, like a dynamic array. The functions are written once per map type from the
// text below, with the key and value types filled in.
package c89

import "core:strings"

import "../../lang"

// the C text of every function a map type has: `$MAP`, `$KEY`, `$VALUE` and the hash and equality of the key are filled in
MAP_FUNCTIONS :: `static long $FIND($MAP map, $KEY key)
{
    unsigned long mask, slot;
    if (map.capacity == 0) return -1;
    mask = (unsigned long)map.capacity - 1;
    slot = $HASH(key) & mask;
    for (;;) {
        if (map.state[slot] == 0) return -1;
        if (map.state[slot] == 1 && $EQUAL(map.keys[slot], key)) return (long)slot;
        slot = (slot + 1) & mask;
    }
}

static void $GROW($MAP *map, long capacity)
{
    $MAP bigger;
    long index;
    unsigned long mask, slot;
    if (map->allocator.allocate == NULL && map->keys == NULL) map->allocator = funC_context.allocator;
    bigger = *map;
    bigger.keys = ($KEY *)funC_allocate(map->allocator, (unsigned long)capacity * sizeof($KEY));
    bigger.values = ($VALUE *)funC_allocate(map->allocator, (unsigned long)capacity * sizeof($VALUE));
    bigger.state = (unsigned char *)funC_allocate(map->allocator, (unsigned long)capacity);
    memset(bigger.state, 0, (unsigned long)capacity);
    bigger.length = map->length;
    bigger.used = map->length;
    bigger.capacity = capacity;
    mask = (unsigned long)capacity - 1;
    for (index = 0; index < map->capacity; index++) {
        if (map->state[index] != 1) continue;
        slot = $HASH(map->keys[index]) & mask;
        while (bigger.state[slot] == 1) slot = (slot + 1) & mask;
        bigger.state[slot] = 1;
        bigger.keys[slot] = map->keys[index];
        bigger.values[slot] = map->values[index];
    }
    if (map->capacity > 0) {
        funC_release(map->allocator, map->keys);
        funC_release(map->allocator, map->values);
        funC_release(map->allocator, map->state);
    }
    *map = bigger;
}

static void $SET($MAP *map, $KEY key, $VALUE value)
{
    unsigned long mask, slot;
    long found = $FIND(*map, key);
    if (found >= 0) {
        map->values[found] = value;
        return;
    }
    if ((map->used + 1) * 4 > map->capacity * 3) {
        $GROW(map, map->capacity == 0 ? 8 : (map->length * 2 >= map->capacity ? map->capacity * 2 : map->capacity));
    }
    mask = (unsigned long)map->capacity - 1;
    slot = $HASH(key) & mask;
    while (map->state[slot] == 1) slot = (slot + 1) & mask;
    if (map->state[slot] == 0) map->used++;
    map->state[slot] = 1;
    map->keys[slot] = key;
    map->values[slot] = value;
    map->length++;
}

static $VALUE $GET($MAP map, $KEY key)
{
    $VALUE result;
    long found = $FIND(map, key);
    if (found >= 0) return map.values[found];
    memset(&result, 0, sizeof result);
    return result;
}

static int $HAS($MAP map, $KEY key)
{
    return $FIND(map, key) >= 0;
}

static void $REMOVE($MAP *map, $KEY key)
{
    long found = $FIND(*map, key);
    if (found < 0) return;
    map->state[found] = 2;
    map->length--;
}

static void $CLEAR($MAP *map)
{
    if (map->capacity > 0) memset(map->state, 0, (unsigned long)map->capacity);
    map->length = 0;
    map->used = 0;
}

static void $DELETE($MAP *map)
{
    if (map->capacity > 0) {
        funC_release(map->allocator, map->keys);
        funC_release(map->allocator, map->values);
        funC_release(map->allocator, map->state);
    }
    memset(map, 0, sizeof *map);
}

static $MAP $MAKE(funC_Allocator allocator)
{
    $MAP map;
    memset(&map, 0, sizeof map);
    map.allocator = allocator;
    return map;
}
`

// the functions of a map type, written once; `which` is the name of the one wanted: "find", "set", "get", "has", ...
map_function :: proc(generator: ^Generator, map_type: lang.Type, which: string) -> string {
	tree := generator.tree
	entry := tree.type_entries[lang.underlying(tree, map_type)]
	key, value := lang.Type(entry.count), entry.element
	base := mangled_name(generator, lang.underlying(tree, map_type))
	prefix := temporary(generator, "funC_%s_", base)
	if !generator.defined_helpers[prefix] {
		generator.defined_helpers[prefix] = true
		generator.uses_string = true
		allocate_helper(generator)
		release_helper(generator)
		context_variable(generator)
		define_type(generator, lang.underlying(tree, map_type))
		key_kind := lang.underlying_kind(tree, key)
		hash: string
		switch {
		case key_kind == .String:
			hash = hash_string_helper(generator)
		case key_kind == .I64 || key_kind == .U64:
			hash = hash_word_64_helper(generator)
		case:
			hash = hash_word_helper(generator)
		}
		text := MAP_FUNCTIONS
		replacements := [?][2]string {
			{"$HASH", hash},
			{"$FIND", temporary(generator, "%sfind", prefix)}, {"$GROW", temporary(generator, "%sgrow", prefix)},
			{"$SET", temporary(generator, "%sset", prefix)}, {"$GET", temporary(generator, "%sget", prefix)},
			{"$HAS", temporary(generator, "%shas", prefix)}, {"$REMOVE", temporary(generator, "%sremove", prefix)},
			{"$CLEAR", temporary(generator, "%sclear", prefix)}, {"$DELETE", temporary(generator, "%sdelete", prefix)},
			{"$MAKE", temporary(generator, "%smake", prefix)},
			{"$MAP", c_type_name(generator, lang.underlying(tree, map_type))}, {"$KEY", c_type_name(generator, key)}, {"$VALUE", c_type_name(generator, value)},
		}
		// the key's equality is written as `$EQUAL(a, b)`: a string is compared by content, anything else with ==
		if key_kind == .String {
			text, _ = strings.replace_all(text, "$EQUAL(map.keys[slot], key)", temporary(generator, "%s(map.keys[slot], key) == 0", string_compare_helper(generator)), generator.temporary)
		} else {
			text, _ = strings.replace_all(text, "$EQUAL(map.keys[slot], key)", "map.keys[slot] == key", generator.temporary)
		}
		for pair in replacements do text, _ = strings.replace_all(text, pair[0], pair[1], generator.temporary)
		strings.write_string(&generator.helper_definitions, text)
		strings.write_string(&generator.helper_definitions, "\n")
		// a program uses some of these, and a static function nobody calls is an error under -Werror
		for pair in replacements do if strings.has_prefix(pair[1], prefix) do append(&generator.kept, Kept{pair[1], 2})
	}
	return temporary(generator, "%s%s", prefix, which)
}

// `funC_hash_word(x)`: mixes the bits of a number so that keys that are close are not slots that are close
hash_word_helper :: proc(generator: ^Generator) -> string {
	return helper(generator, "funC_hash_word", `static unsigned long funC_hash_word(unsigned long x)
{
    x &= 0xFFFFFFFFUL;
    x = ((x >> 16) ^ x) * 0x45d9f3bUL & 0xFFFFFFFFUL;
    x = ((x >> 16) ^ x) * 0x45d9f3bUL & 0xFFFFFFFFUL;
    return (x >> 16) ^ x;
}
`)
}

hash_word_64_helper :: proc(generator: ^Generator) -> string {
	hash_word_helper(generator)
	define_type(generator, lang.Type(lang.Type_Kind.U64))
	return helper(generator, "funC_hash_word_64", `static unsigned long funC_hash_word_64(funC_u64 x)
{
    return funC_hash_word((unsigned long)((x ^ (x >> 32)) & 0xFFFFFFFFUL));
}
`)
}

// FNV-1a over the bytes of a string
hash_string_helper :: proc(generator: ^Generator) -> string {
	define_type(generator, lang.TYPE_STRING)
	return helper(generator, "funC_hash_string", `static unsigned long funC_hash_string(funC_String s)
{
    unsigned long h = 2166136261UL;
    long i;
    for (i = 0; i < s.length; i++) {
        h ^= (unsigned char)s.data[i];
        h = (h * 16777619UL) & 0xFFFFFFFFUL;
    }
    return h;
}
`)
}

// `funC_Map_..._lookup(map, key)`: what `v, ok := m[k]` reads: the value and whether the key was there
map_lookup_helper :: proc(generator: ^Generator, map_type, tuple: lang.Type) -> string {
	tree := generator.tree
	entry := tree.type_entries[lang.underlying(tree, map_type)]
	name := temporary(generator, "%slookup", strings.trim_suffix(map_function(generator, map_type, "x"), "x"))
	find := map_function(generator, map_type, "find")
	text := temporary(generator, `static %s %s(%s map, %skey)
{{
    %sresult;
    long found = %s(map, key);
    if (found >= 0) result = map.values[found];
    else memset(&result, 0, sizeof result);
    return %s(result, found >= 0);
}}
`, c_type_name(generator, tuple), name, c_type_name(generator, lang.underlying(tree, map_type)), c_type(generator, lang.Type(entry.count)), c_type(generator, entry.element), find, tuple_helper(generator, tuple))
	return helper(generator, name, text)
}
