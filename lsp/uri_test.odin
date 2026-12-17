package main

import "core:testing"

@(test)
test_uri_path :: proc(t: ^testing.T) {
	testing.expect_value(t, uri_path("file:///d%3A/dev/a.func"), "d:/dev/a.func")
	testing.expect_value(t, uri_path("file:///c:/dir/a.func"), "c:/dir/a.func")
	// a view lives under the path of its .func, so it finds the same func.project
	testing.expect_value(t, uri_path("funcview:/d%3A/dev/a.func.fgd"), "d:/dev/a.func.fgd")
	testing.expect_value(t, uri_path("funcview:///d%3A/dev/a.func.fgd"), "d:/dev/a.func.fgd")
	testing.expect_value(t, uri_path("/home/me/a.func"), "/home/me/a.func")
}
