package lang

// The version of the language and its tools. The canonical `.func` text and the syntax file format are the two things a
// program or a user's files depend on: FORMAT changes when either would read differently (a kind renamed, a part
// removed), and the release notes then say how to move a file over. Adding a kind or a part doesn't change it.
VERSION :: "0.1.0"
FORMAT :: 2 // 2: `import` has an alias, `struct` and `union` have parameters; a syntax file must spell them (`[alias ' ']`, `[parameters*', ']`)
