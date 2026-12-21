.globl _start
.text
_start:
    # Set up the stack ourselves: registers have no reset value on real hardware.
    # Memory is 8 KB and wraps, so the stack grows down from 0x1FFC.
    li  sp, 0x2000
    jal main            # jal ra, main: main's `ret` comes back here

    # Halt: write 1 (pass) to tohost; the testbench stops on a store to this address
    li  t0, 0x1000      # tohost: between the code (bottom) and the stack (top)
    li  t1, 1
    sw  t1, 0(t0)

halt:
    j   halt
