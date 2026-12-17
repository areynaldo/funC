(package main)
(import "core:fmt")

(defconst LENGTH 4)
(defconst SCALE 2.5)
(directive assert  (> LENGTH 0) "the showcase needs a length")

(defenum Color (enum_member Red) (enum_member Green 5) (enum_member Blue))

(defenum Flag (enum_member Fast) (enum_member Strong) (enum_member Wet))
(bit_set Flags Flag)
(distinct Meters f32)

(defstruct Point
    x:int
    y:int)

(defstruct Node
    value:int
    next:(pointer_to Node))

(defstruct Particles
    x:f32
    y:f32)
(defstruct Circle
    radius:f32)

(defstruct Rectangle
    width:f32
    height:f32)

(defunion Shape Circle Rectangle)

(type_alias Operation (proc_type (int int) int))

(defn add [a:int b:int] -> int
    (do
        (return (+ a b))))

(defn maximum [a:(poly_type T) b:T] -> T
    (do
        (if (> a b)
            (do
                (return a)))
        (return b)))

(defn swap [a:(pointer_to (poly_type T)) b:(pointer_to T)]
    (do
        (def temporary (deref a))
        (set! (deref a) (deref b))
        (set! (deref b) temporary)))

(defn apply [operation:Operation a:int b:int] -> int
    (do
        (return (operation a b))))

(defn area [shape:Shape] -> f32
    (do
        (type_switch value shape
            (case (Circle)
                (return (* (* 3.0 value.radius) value.radius)))
            (case (Rectangle)
                (return (* value.width value.height)))
            (case ()
                (return 0.0)))))

(defn sum_all [items:(slice_type int)] -> int
    (do
        (def sum 0)
        (for_each item items
            (do
                (+= sum item)))
        (return sum)))

(defn collect_squares [count:int allocator:Allocator] -> (dynamic_array int)
    (do
        (def result (make (dynamic_array int) allocator))
        (for_range i 0 count
            (do
                (append (addr_of result) (* i i))))
        (return result)))

(defn smallest [items:(dynamic_array (poly_type T))] -> T
    (do
        (def best (aref items 0))
        (for_each item items
            (do
                (if (< item best)
                    (do
                        (set! best item)))))
        (return best)))

(defn main []
    (do
        (def numbers :(array_of LENGTH int))
        (for_range i 0 LENGTH
            (do
                (set! (aref numbers i) (* i i))))
        (def total 0)
        (for_each element numbers
            (do
                (+= total element)))
        (fmt.println "total:" total "length:" (len numbers))

        (def window (subseq numbers 1 3))
        (fmt.println "window:" (len window) (aref window 0) (aref window 1))

        (def point (struct_lit Point 3 4))
        (def reference (addr_of point))
        (+= reference.x 10)
        (fmt.println point.x reference.y)
        (def named (struct_lit Point (field_init y 9) (field_init x 8)))
        (fmt.println named.x named.y)

        (def first (struct_lit Node 1 nil))
        (def second (struct_lit Node 2 (addr_of first)))
        (fmt.println second.next.value)

        (def color Color.Green)
        (switch color
            (case (Color.Red)
                (fmt.println "red"))
            (case (Color.Green Color.Blue)
                (fmt.println "green or blue" (int color))))

        (def flags (struct_lit Flags Flag.Fast))
        (incl (addr_of flags) Flag.Wet)
        (if (in Flag.Wet flags)
            (do
                (fmt.println "wet")))
        (fmt.println (in Flag.Strong flags))

        (fmt.println (area (struct_lit Circle 2.0)) (area (struct_lit Rectangle 2.0 3.0)))
        (fmt.println (maximum 3 9) (maximum 2.5 1.5))
        (def x 1)
        (def y 2)
        (swap (addr_of x) (addr_of y))
        (fmt.println x y)
        (fmt.println (apply add 20 22))

        (def length (+ (Meters 2.5) (Meters 1)))
        (fmt.println (* (f32 length) SCALE))

        (def particles :(soa_array_of LENGTH Particles))
        (set! (aref particles 1).x 1.5)
        (set! (aref particles 1).y (* (aref particles 1).x 2))
        (fmt.println (aref particles 1).y (len particles))

        (def heap (new int))
        (set! (deref heap) 7)
        (fmt.println (deref heap))
        (free heap)

        (def values (make (slice_type int) 3))
        (set! (aref values 0) 5)
        (fmt.println (aref values 0) (len values))
        (delete values)

        (def growing :(dynamic_array int))
        (for_through i 1 10
            (do
                (append (addr_of growing) (* i i))))
        (fmt.println (len growing) (cap growing) (aref growing 9) (sum_all (subseq growing 2 5)))
        (fmt.println (pop (addr_of growing)) (len growing))
       (((((((((( (append (addr_of growing) 7 8)
        (inject_at (addr_of growing) 0 100)
        (ordered_remove (addr_of growing) 1)
        (unordered_remove (addr_of growing) 0)
        (resize (addr_of growing) 3)
        (reserve (addr_of growing) 64)
        (fmt.println (len growing) (cap growing) (aref growing 0) (aref growing 1) (aref growing 2))
        (resize (addr_of growing) 5)
        (fmt.println (len growing) (aref growing 4))
        (delete growing)

        (def fixed (struct_lit (slice_type int) 3 4 5))
        (def empty :(slice_type int) nil)
        (fmt.println (sum_all fixed) (sum_all (struct_lit (slice_type int) 1 2)) (= empty nil) (= fixed nil))

        (def arena (arena_allocator 1024))
        (def squares (collect_squares 6 arena))
        (fmt.println (aref squares 5) (len squares) (smallest squares))
        (arena_reset arena)
        (def reused (new int arena))
        (fmt.println (deref reused))
        (arena_destroy arena)

        (defer (fmt.println "deferred"))
        (for_through i 0 10
            (do
                (if (= i 2)
                    (do
                        (continue)))
                (if (> i 3)
                    (do
                        (break)))
                (defer (fmt.println "loop" i))))
        (no_bounds_check
            (do
                (fmt.println (aref numbers 2))))))