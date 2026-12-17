package main

import "core:fmt"

main :: proc() {
    a: [5]f32

    #no_bounds_check {
        x := a[0] + a[6]
    }

}