/* funC C API (design, version 0)
 *
 * One tree, many views: read a program in any syntax, walk it, ask what is where on screen, edit it by node,
 * and write it out in any syntax or as C89. Meant for editors, visualizations and tools.
 *
 * Rules the whole API follows (the longer reasoning is in docs/C_API.md):
 *  - Everything is a handle or a plain value. No global state: a `fc_context` holds the syntaxes.
 *  - Text is `fc_str` (pointer and length, no NUL needed, UTF-8). The library never keeps a pointer you gave it past the call,
 *    unless the function says so, and a string it gives you lives as long as the handle it came from.
 *  - Every function that can fail returns an `fc_status` and puts its result in an out parameter.
 *  - Nodes are small values, valid for the tree they came from until the tree is edited or freed. `fc_uid` is the identity
 *    that survives edits and re-parses.
 *  - Nothing is thread-safe on one handle. Different contexts and trees can be used from different threads;
 *    a context is read-only once syntaxes are loaded, so several trees can share it.
 *  - Sizes of structs you fill in go in their first field (`size`), so a new field is not a new ABI.
 */
#ifndef FUNC_H
#define FUNC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && defined(FC_SHARED)
#  define FC_API __declspec(dllimport)
#elif defined(_WIN32) && defined(FC_BUILD_SHARED)
#  define FC_API __declspec(dllexport)
#else
#  define FC_API
#endif

#define FC_VERSION_MAJOR 0
#define FC_VERSION_MINOR 1
#define FC_FORMAT 1 /* the .func text and syntax file format: same as `funC version` */

/* ---- basics ---------------------------------------------------------------------------------------------------- */

typedef struct fc_str { const char *data; size_t length; } fc_str; /* UTF-8, not NUL terminated */
/* a string literal as an fc_str: compound literals are C99, so C89 code fills the two fields by hand */
#ifdef __cplusplus
#  define FC_STR(literal) (fc_str{ (literal), sizeof(literal) - 1 })
#else
#  define FC_STR(literal) ((fc_str){ (literal), sizeof(literal) - 1 })
#endif

typedef enum fc_status {
	FC_OK = 0,
	FC_ERROR_INVALID = 1,   /* a bad argument: a handle from another tree, an unknown name */
	FC_ERROR_PARSE = 2,     /* the text didn't parse: the tree is still there, with `(unparsed ...)` lines; see diagnostics */
	FC_ERROR_SYNTAX = 3,    /* a syntax file is wrong: see the diagnostics of the load */
	FC_ERROR_STALE = 4,     /* a node or a uid from before an edit that removed it */
	FC_ERROR_UNSUPPORTED = 5,
	FC_ERROR_NOMEM = 6
} fc_status;

typedef uint32_t fc_uid;  /* identity of a node across edits and re-parses; 0 is "none" */
typedef uint32_t fc_kind; /* an index into the table of kinds, see fc_kind_info */

typedef struct fc_context fc_context; /* the syntaxes, the views, the project settings */
typedef struct fc_tree    fc_tree;    /* a program: nodes, comments, diagnostics; owns its text */
typedef struct fc_render  fc_render;  /* a tree written in one view, with where each node ended up */

/* `size` of the struct you pass goes first, so the library knows which fields you wrote. */
typedef struct fc_allocator {
	void *(*allocate)(void *user, size_t size);
	void  (*release)(void *user, void *memory, size_t size);
	void  *user;
} fc_allocator; /* zero means malloc and free */

typedef struct fc_config {
	size_t       size;       /* sizeof(fc_config) */
	fc_allocator allocator;
	int          builtin_syntaxes; /* 0 or 1: load the syntaxes built into the library (default 1) */
} fc_config;

/* A place in a text: byte offset, and line and column derived from it (columns count bytes; `fc_utf16_column` converts). */
typedef struct fc_position { uint32_t offset, line, column; } fc_position;
typedef struct fc_span { uint32_t start, end; } fc_span; /* byte offsets in the text the node came from or was printed into */

/* ---- context: syntaxes and views ------------------------------------------------------------------------------- */

FC_API fc_status fc_context_create(const fc_config *config, fc_context **out); /* config may be NULL */
FC_API void      fc_context_destroy(fc_context *context);

/* Syntax files: from a text (a `.syntax` file), or from a folder of them. Diagnostics describe a refused file. */
FC_API fc_status fc_context_load_syntax(fc_context *context, fc_str text, fc_str path_for_messages);
FC_API fc_status fc_context_load_syntax_folder(fc_context *context, fc_str folder);

typedef struct fc_syntax_info {
	size_t size;
	fc_str name;      /* "python" */
	fc_str title;     /* "Python" */
	fc_str extension; /* ".fpy" */
	int    layout;    /* 0 lines, 1 indent, 2 free */
} fc_syntax_info;
FC_API size_t    fc_syntax_count(const fc_context *context);
FC_API fc_status fc_syntax_at(const fc_context *context, size_t index, fc_syntax_info *out);
FC_API fc_status fc_syntax_find(const fc_context *context, fc_str name, fc_syntax_info *out);

/* ---- reflection: what kinds of nodes there are ---------------------------------------------------------------- */

typedef enum fc_field_type { FC_FIELD_CHILD, FC_FIELD_LIST, FC_FIELD_ATOM } fc_field_type;
typedef struct fc_field_info { fc_str name; fc_field_type type; int optional; } fc_field_info;
typedef struct fc_kind_info {
	size_t size;
	fc_kind kind;
	fc_str  name;           /* "call": the name the tree form uses */
	size_t  field_count;
	const fc_field_info *fields; /* static: valid for the life of the program */
	int     is_expression;
	int     is_statement;
	int     is_declaration;
} fc_kind_info;
FC_API size_t    fc_kind_count(void);
FC_API fc_status fc_kind_at(fc_kind kind, fc_kind_info *out);
FC_API fc_status fc_kind_find(fc_str name, fc_kind *out);

/* ---- trees ----------------------------------------------------------------------------------------------------- */

typedef struct fc_diagnostic {
	size_t size;
	int     severity;   /* 0 error, 1 warning, 2 note */
	int     code;       /* stable number per kind of mistake: `funC explain <code>` */
	fc_span span;       /* in the text of the tree or the render it came from */
	fc_str  message;    /* "expected `)`, found the end of the line" */
	fc_str  label;      /* what to say under the underlined code */
	fc_str  help;       /* a suggestion in words */
	fc_uid  node;       /* the node it is about, 0 for a parse error */
} fc_diagnostic;

/* Read a program in a view. Text is copied; the tree owns it. A parse error still gives a tree (broken lines are
 * `unparsed` nodes), so an editor always has something to show; the status says FC_ERROR_PARSE and diagnostics say why. */
FC_API fc_status fc_tree_parse(fc_context *context, fc_str syntax_name, fc_str text, fc_tree **out);
FC_API void      fc_tree_destroy(fc_tree *tree);

/* Parse again after an edit, keeping uids: nodes that stayed get the same fc_uid. Replaces what `tree` holds. */
FC_API fc_status fc_tree_reparse(fc_tree *tree, fc_str syntax_name, fc_str new_text);

FC_API size_t    fc_tree_diagnostic_count(const fc_tree *tree);
FC_API fc_status fc_tree_diagnostic_at(const fc_tree *tree, size_t index, fc_diagnostic *out);
FC_API fc_status fc_tree_check(fc_tree *tree); /* names and types: adds to the diagnostics; the status is FC_OK when there are none */

/* ---- nodes ----------------------------------------------------------------------------------------------------- */

typedef struct fc_node { const fc_tree *tree; uint32_t id; } fc_node; /* a value: copy it, compare ids; id 0 is "no node" */
#ifdef __cplusplus
#  define FC_NO_NODE (fc_node{ 0, 0 })
#else
#  define FC_NO_NODE ((fc_node){ 0, 0 })
#endif

FC_API fc_node  fc_tree_root(const fc_tree *tree);
FC_API fc_kind  fc_node_kind(fc_node node);
FC_API fc_uid   fc_node_uid(fc_node node);
FC_API fc_node  fc_node_find_uid(const fc_tree *tree, fc_uid uid); /* FC_NO_NODE when it is gone */
FC_API fc_node  fc_node_parent(fc_node node);
FC_API fc_span  fc_node_span(fc_node node);      /* in the text it was parsed from */
FC_API fc_str   fc_node_atom(fc_node node);      /* the name or literal text of an `id`, `str`, `int`, ...; empty for others */

/* Fields by name or index, as the kind's table lists them. */
FC_API fc_node  fc_node_child(fc_node node, fc_str field);
FC_API size_t   fc_node_list_count(fc_node node, fc_str field);
FC_API fc_node  fc_node_list_at(fc_node node, fc_str field, size_t index);

/* Comments and marks the tree keeps for a node: doc comments, notes, trailing comment, and which spelling it was written in. */
typedef struct fc_node_notes { fc_str doc, note, trailing, spelling; int blank_before; } fc_node_notes;
FC_API fc_status fc_node_notes_get(fc_node node, fc_node_notes *out);

/* A cursor, for walking a whole tree without allocating: depth first, in source order. */
typedef struct fc_cursor { fc_node node; uint32_t stack[64]; uint32_t depth; } fc_cursor;
FC_API fc_cursor fc_cursor_start(fc_node root);
FC_API int       fc_cursor_first_child(fc_cursor *cursor);   /* 1 if moved */
FC_API int       fc_cursor_next_sibling(fc_cursor *cursor);
FC_API int       fc_cursor_parent(fc_cursor *cursor);

/* Visitor, for the common case. Return 0 to go on, 1 to skip the children, 2 to stop. */
typedef int (*fc_visit_fn)(void *user, fc_node node, uint32_t depth);
FC_API void fc_walk(fc_node root, fc_visit_fn visit, void *user);

/* ---- views: writing a tree, and where everything went --------------------------------------------------------- */

/* The text of the tree in a view, with the position of every node in it. This is what an editor draws and a
 * visualization lines things up with. The render has its own text; node spans in it are in that text. */
FC_API fc_status fc_render_create(const fc_tree *tree, fc_str syntax_name, fc_render **out);
FC_API void      fc_render_destroy(fc_render *render);

FC_API fc_str    fc_render_text(const fc_render *render);
FC_API size_t    fc_render_line_count(const fc_render *render);
FC_API fc_span   fc_render_line(const fc_render *render, size_t line);        /* byte range, no newline */
FC_API fc_position fc_render_position(const fc_render *render, uint32_t offset);
FC_API uint32_t  fc_utf16_column(fc_str line_text, uint32_t byte_column);      /* for editors that count UTF-16 */

/* Node to range, and cursor to node. */
FC_API fc_status fc_render_node_span(const fc_render *render, fc_node node, fc_span *out);
FC_API fc_node   fc_render_node_at(const fc_render *render, uint32_t offset); /* the innermost node there (the render keeps its tree) */

/* The pieces the text is made of, in order, for highlighting, hit testing and layout. A run is a stretch of text that
 * belongs to one node; `role` says what part it is. */
typedef enum fc_role {
	FC_ROLE_KEYWORD, FC_ROLE_NAME, FC_ROLE_FUNCTION, FC_ROLE_TYPE, FC_ROLE_PACKAGE, FC_ROLE_CONSTANT,
	FC_ROLE_NUMBER, FC_ROLE_STRING, FC_ROLE_OPERATOR, FC_ROLE_PUNCTUATION, FC_ROLE_COMMENT, FC_ROLE_SPACE
} fc_role;
typedef struct fc_run { fc_span span; uint32_t node; fc_role role; } fc_run;
FC_API size_t    fc_render_run_count(const fc_render *render);
FC_API fc_run    fc_render_run_at(const fc_render *render, size_t index);

/* ---- edits: change a tree by node, not by text -------------------------------------------------------------- */

/* Edits are ops, applied together or not at all. An op names nodes by uid, so a batch survives the ones before it.
 * After a batch the tree is valid again and every uid that survived keeps its identity. */
typedef enum fc_op_kind {
	FC_OP_REPLACE,        /* node := the tree in `text` (read in `syntax`) */
	FC_OP_INSERT_BEFORE,  /* a declaration or statement before `node`, in a list */
	FC_OP_INSERT_AFTER,
	FC_OP_REMOVE,
	FC_OP_RENAME,         /* every use of the symbol `node` declares gets `text` as its name */
	FC_OP_SET_COMMENT,    /* text becomes the doc comment of `node` */
	FC_OP_SET_ATOM        /* the literal or name of `node` */
} fc_op_kind;
typedef struct fc_op { fc_op_kind kind; fc_uid node; fc_str syntax; fc_str text; } fc_op;

FC_API fc_status fc_tree_apply(fc_tree *tree, const fc_op *ops, size_t count); /* all or none; diagnostics say why none */
FC_API fc_status fc_tree_undo(fc_tree *tree);   /* one batch back */
FC_API fc_status fc_tree_redo(fc_tree *tree);
/* What the last batch changed: uids added, removed, and nodes whose text changed. Lets an editor redraw only that. */
typedef struct fc_change { fc_uid node; int what; /* 0 added, 1 removed, 2 changed */ } fc_change;
FC_API size_t    fc_tree_change_count(const fc_tree *tree);
FC_API fc_change fc_tree_change_at(const fc_tree *tree, size_t index);

/* ---- compile ---------------------------------------------------------------------------------------------------- */

/* The program as C89, in a string the tree owns until the next call or its destruction. */
FC_API fc_status fc_tree_compile_c89(fc_tree *tree, fc_str *out);

/* ---- plug-ins: decorations for a view ------------------------------------------------------------------------- */

/* A visualization is a function that looks at a render and adds marks. The host decides how to draw them. */
typedef struct fc_decoration { fc_span span; uint32_t node; int kind; fc_str text; uint32_t color; } fc_decoration;
typedef struct fc_decoration_sink { void *user; void (*add)(void *user, const fc_decoration *decoration); } fc_decoration_sink;
typedef void (*fc_pass_fn)(void *user, const fc_tree *tree, const fc_render *render, fc_decoration_sink sink);
FC_API fc_status fc_context_register_pass(fc_context *context, fc_str name, fc_pass_fn pass, void *user);
FC_API fc_status fc_render_run_passes(const fc_render *render, fc_decoration_sink sink); /* all registered passes, in order */

/* ---- diagnostics of the library itself ----------------------------------------------------------------------- */

FC_API fc_str fc_status_text(fc_status status);
FC_API fc_str fc_last_error(const fc_context *context); /* a sentence about the last FC_ERROR_INVALID or _SYNTAX */

#ifdef __cplusplus
}
#endif
#endif
