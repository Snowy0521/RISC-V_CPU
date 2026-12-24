.section .text.init, "ax", @progbits
.globl _start
_start:
    # Set up the stack ourselves: registers have no reset value on real hardware.
    # It grows down from the end of the 64 KB RAM (see link.ld).
    la  sp, _stack_top
    jal main            # jal ra, main: main's `ret` comes back here

    # Halt: write 1 (pass) to tohost; the testbench stops on a store to this address
    la  t0, tohost
    li  t1, 1
    sw  t1, 0(t0)

halt:
    j   halt

# Spike's host interface uses both symbols, 8 bytes each. We only write tohost.
.section .tohost, "aw", @progbits
.align 6
.globl tohost
tohost:
    .dword 0
.align 6
.globl fromhost
fromhost:
    .dword 0
