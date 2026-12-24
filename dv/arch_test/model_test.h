// Target-specific macros required by riscv-arch-test (framework 3.x): how a test starts and
// halts on this core, and where its signature lives. Each macro expands to one line, hence the ';'.
#ifndef MODEL_TEST_H
#define MODEL_TEST_H

#define RVMODEL_BOOT

// Same convention as sw/main.c: tohost = 1 stops the simulation. It only means "ran to the end":
// these tests do not check themselves, the result is the signature.
#define RVMODEL_HALT                                                    \
    la t0, tohost;                                                      \
    li t1, 1;                                                           \
    sw t1, 0(t0);                                                       \
    1: j 1b;

// Signature: the test stores its results between begin_signature and end_signature. Spike finds
// these symbols, and tohost/fromhost, by name.
#define RVMODEL_DATA_BEGIN                                              \
    .pushsection .tohost,"aw",@progbits;                                \
    .align 6; .global tohost;   tohost:   .dword 0;                     \
    .align 6; .global fromhost; fromhost: .dword 0;                     \
    .popsection;                                                        \
    .align 4; .global begin_signature; begin_signature:

#define RVMODEL_DATA_END                                                \
    .align 4; .global end_signature; end_signature:

// No console on this core
#define RVMODEL_IO_INIT
#define RVMODEL_IO_WRITE_STR(_R, _STR)
#define RVMODEL_IO_CHECK()
#define RVMODEL_IO_ASSERT_GPR_EQ(_S, _R, _I)

#endif
