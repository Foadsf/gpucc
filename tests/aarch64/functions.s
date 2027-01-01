// Functions and data for main.c: sections, labels, constants near the code, jumps, relocations.
# A line of a preprocessor is a comment.
	.arch armv8-a
	.text
	.align 2
	.global sum, text_of, numbers, next_id, pick, constant, call_back, tail, counted, sections_ok
	.type sum, %function
sum:	mov x2, xzr			// long sum(const long* p, long n)
	cbz x1, 2f
1:	ldr x3, [x0], #8 ; add x2, x2, x3
	subs x1, x1, #1
	b.ne 1b
2:	mov x0, x2
	ret
	.size sum, . - sum

	.type text_of, %function
text_of: adrp x1, table
	add x1, x1, :lo12:table
	ldr x0, [x1, w0, uxtw #3]
	ret

counter	.req x9
	.set STEP, 4 * (2 + 1) - 2
	.type next_id, %function
next_id:
	adrp	x10, id
	ldr	w9, [x10, #:lo12:id]
	add	counter, counter, #STEP	/* a comment
					   over two lines */
	str	w9, [x10, #:lo12:id]
	mov	w0, w9
	ret
	.unreq counter

	.type pick, %function
pick:	tbz w0, #0, 1f
	adr x0, near
	ldr w0, [x0, 4]
	ret
1:	ldr w0, near
	ret
near:	.word 11, 22
	.byte 'a', '\n', 1, 2
	.p2align 2

	.type constant, %function
constant:
	ldr x0, =0x1122334455667788
	ldr x1, =id
	ldr w2, =0x10000
	ldr w1, [x1]
	add x0, x0, x1
	add x0, x0, x2
	ret
	.ltorg

	.type call_back, %function
call_back:			// long call_back(long (*f)(long), long x): f(x) + from_c(x)
	stp x29, x30, [sp, #-32]!
	mov x29, sp
	stp x19, x20, [sp, #16]
	mov x19, x1
	mov x9, x0
	mov x0, x1
	blr x9
	mov x20, x0
	mov x0, x19
	bl from_c
	add x0, x0, x20
	ldp x19, x20, [sp, #16]
	ldp x29, x30, [sp], #32
	ret
	.type tail, %function
tail:	b from_c

	.type counted, %function
counted:			// how many times this thread has called it
	mrs x1, tpidr_el0
	adrp x2, :gottprel:mine
	ldr x2, [x2, :gottprel_lo12:mine]
	ldr w0, [x1, x2]
	add w0, w0, 1
	str w0, [x1, x2]
	ret

	.type sections_ok, %function
sections_ok:
	adrp x0, :got:from_c
	ldr x0, [x0, :got_lo12:from_c]
	adrp x1, :got:local
	ldr x1, [x1, :got_lo12:local]
	ldr w1, [x1]
	cmp w1, #77
	csel x0, x0, xzr, eq
	ret

	.section .rodata.names, "aMS", %progbits, 1
.Lzero:	.string "zero"
.Lone:	.asciz "one; // no comment"
.Ltwo:	.ascii "tw", "o\0"
	.section .data.rel.ro, "aw"
	.balign 8
table:	.xword .Lzero, .Lone, .Ltwo
	.type numbers, %object
	.size numbers, 32
numbers: .quad 1, -2, 0xff, 1b - 1b
	.data
	.word 0
local:	.word 77
id:	.word 100
	.section .tbss, "awT", %nobits
	.align 2
mine:	.zero 4
	.section .note.GNU-stack, "", %progbits
