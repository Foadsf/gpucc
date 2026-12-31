# Second names of a function: all have its kind and size, however long the chain is
        .text
        .globl  first, zeta, middle, alpha
        .type   first, @function
first:  ret
        .size   first, . - first
        .set    zeta, first
        .set    middle, zeta
        .set    alpha, middle
