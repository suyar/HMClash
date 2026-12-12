.section .tbss,"awT",@nobits
.p2align 3
.type hm_g, %tls_object
hm_g:
    .zero 8
.size hm_g, 8

.text
.macro hm_tls name, op
.p2align 2
.global \name
.hidden \name
.type \name, %function
\name:
    // The Go arm64 caller stores its frame pointer at SP-8.
    stp x1, x30, [sp, #-32]!
    adrp x0, :tlsdesc:hm_g
    ldr x1, [x0, :tlsdesc_lo12:hm_g]
    add x0, x0, :tlsdesc_lo12:hm_g
    .tlsdesccall hm_g
    blr x1
    mrs x1, tpidr_el0
    \op x28, [x1, x0]
    ldp x1, x30, [sp], #32
    ret
.size \name, .-\name
.endm
hm_tls x_hm_load_g, ldr
hm_tls x_hm_save_g, str
