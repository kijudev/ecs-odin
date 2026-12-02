package bench

main :: proc() {
	context.allocator = counting_allocator()

	cases := make([dynamic]Case)
	append(&cases, ..flat_cases)
	append(&cases, ..hierarchy_cases)

	run("oecs", cases[:])
}
