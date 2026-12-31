# Instructions that C libraries use in assembly language, each result checked by tests/asm/main.c
        .text
        .globl  copy, fill, vectors, x87, bits_of, high, strings
copy:   mov     %rdi, %rax                  # copy(to, from, n)
        cmp     $'\b', %rdx                 # 8; don't take this quote for one
        jc      1f
        test    $7, %edi
        jz      1f
2:      movsb
        dec     %rdx
        test    $7, %edi
        jnz     2b
1:      mov     %rdx, %rcx
        shr     $3, %rcx
        rep
        movsq
        and     $7, %edx
        jz      1f
2:      movsb
        dec     %edx
        jnz     2b
1:      ret
fill:   movzbl  %sil, %eax                  # fill(to, byte, n)
        movabs  $0x101010101010101, %r8
        imul    %r8, %rax
        mov     %rdx, %rcx
        mov     %rdi, %r9
        rep stosb
        mov     %r9, %rax
        ret
vectors: movups (%rdi), %xmm0               # vectors(float a[4], float b[4], double r[4])
        movups  (%rsi), %xmm1
        movaps  %xmm0, %xmm2
        mulps   %xmm1, %xmm2
        addps   %xmm1, %xmm0
        movhlps %xmm2, %xmm3
        unpcklps %xmm3, %xmm3
        cvtps2pd %xmm0, %xmm4
        movupd  %xmm4, (%rdx)
        cvtss2sd %xmm2, %xmm5
        sqrtsd  %xmm5, %xmm5
        movsd   %xmm5, 16(%rdx)
        pxor    %xmm6, %xmm6
        ucomisd %xmm6, %xmm5
        seta    %al
        movzbl  %al, %eax
        cvtsi2sd %eax, %xmm7
        shufps  $0xe4, %xmm7, %xmm7
        movlpd  %xmm7, 24(%rdx)
        stmxcsr -4(%rsp)
        ldmxcsr -4(%rsp)
        ret
x87:    fldl    (%rdi)                      # x87(double *x): x = |x| * 2 + 1 rounded
        fabs
        fadd    %st(0), %st
        fld1
        faddp
        frndint
        fstpl   (%rdi)
        fnstcw  -2(%rsp)
        fldcw   -2(%rsp)
        ret
bits_of: movq   $100, -8(%rsp)              # bits_of(unsigned long v)
        bsr     %rdi, %rax
        bsf     %rdi, %rcx
        shl     $8, %rax
        or      %rcx, %rax
        bt      $4, %rdi
        adc     $0, %rax
        mov     %rdi, %rdx
        bswap   %rdx
        shld    $4, %rdx, %rax
        rol     $3, %eax
        sarq    $2, %rax
        cmovns  %rax, %rcx
        xchg    %rax, %rcx
        lock xadd %rax, -8(%rsp)
        add     -8(%rsp), %rax
        neg     %rax
        not     %rax
        sbb     $-1, %rax
        ret
high:   mov     %rdi, %rax                  # high(unsigned long a, unsigned long b)
        mul     %rsi
        mov     %rdx, %rax
        cqto
        push    $3
        pop     %rcx
        idivq   %rcx
        ret
strings: mov    %rdi, %rdx                  # strings(const char *): its length
        xor     %eax, %eax
        or      $-1, %rcx
        cld
        repne scasb
        lea     -1(%rdi), %rax
        sub     %rdx, %rax
        ret
        .section .note.GNU-stack,"",@progbits
