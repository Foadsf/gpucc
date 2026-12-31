# Sections, symbols and data of a file in assembly language; tests/asm/main.c uses it.
        .file   "sections.s"
        .text
        .globl  sum3
        .type   sum3, @function
sum3:   lea     (%rdi,%rsi), %rax           /* a comment */
        add     %rdx, %rax; ret
        .size   sum3, .-sum3

        .p2align 4,,15
        .globl  far_jumps
        .type   far_jumps,@function
far_jumps:
        xor     %eax, %eax
1:      add     $1, %eax
        cmp     $3, %eax
        jne     1b
        test    %edi, %edi
        je      2f                          # too far for a short jump
        .skip   200, 0x90
        jmp     3f
2:      add     $100, %eax
3:      jmp     4f
        nop
4:      ret
        .size   far_jumps, . - far_jumps

        .globl  through_table
        .type   through_table, @function
through_table:
        lea     .Ltable(%rip), %rdx
        and     $3, %edi
        movslq  (%rdx,%rdi,4), %rax
        add     %rdx, %rax
        notrack jmp *%rax
.La:    mov     $'a', %eax
        ret
.Lb:    movl    $('b' + 1 - 1), %eax
        ret
.Lc:    mov     $(1 << 4 | 3), %eax
        ret
.Ld:    movabs  $0x123456789abcdef0, %rax
        ret
        .size   through_table, .-through_table

        .section .rodata
        .align  4
.Ltable: .long  .La-.Ltable, .Lb-.Ltable, .Lc-.Ltable, .Ld-.Ltable
        .globl  text
text:   .ascii  "one\t\"two\" "
        .string "\x41\102;#/* no comment */"
        .globl  text_size
        .align  8
text_size: .quad text_size - text

        .data
        .globl  numbers, pointer
numbers: .byte  1, -1, 0x7f, 'x'
        .short  0x1234, -2
        .int    1 + 2 * 3, ~0, !0
        .quad   0x1122334455667788, numbers + 4
        .float  1.5
        .double -2.25
pointer: .quad  sum3
        .previous
        .section .init_array,"aw",@init_array
        .align  8
        .quad   at_start
        .bss
        .globl  room
        .align  16
        .type   room, @object
        .size   room, 48
room:   .zero   48
        .comm   shared_room,64,32
        .local  own_room
        .comm   own_room,8,8

        .text
        .type   at_start, @function
at_start:
        movl    $77, room+4(%rip)
        movq    $5, own_room(%rip)
        addq    $6, own_room(%rip)
        mov     own_room(%rip), %rax
        mov     %rax, shared_room+8(%rip)
        ret

        .weak   nobody, weak_one
weak_one: mov   nobody@GOTPCREL(%rip), %rax
        test    %rax, %rax
        sete    %al
        movzbl  %al, %eax
        ret
        .set    other_name, sum3
        .globl  other_name
        .hidden inside
        .globl  inside
        .equ    answer, 42
inside: mov     $answer, %eax
        ret
        .globl  calls
calls:  sub     $8, %rsp
        call    inside
        mov     %eax, %edi
        call    from_c@PLT
        add     $8, %rsp
        ret

        .section .tbss,"awT",@nobits
        .align  4
        .type   per_thread, @object
        .size   per_thread, 4
        .globl  per_thread
per_thread: .zero 4
        .text
        .globl  next_of_thread
next_of_thread:
        movl    %fs:per_thread@tpoff, %eax
        add     $1, %eax
        movq    per_thread@gottpoff(%rip), %rdx
        movl    %eax, %fs:(%rdx)
        ret
        .section .note.GNU-stack,"",@progbits
