# Included at _start of every generated program.
# Clear all registers: riscv-dv leaves the one it picks as tp uninitialized, and programs read it.
# After reset the core has 0 in x2, but Spike has 0x8000.
.irp n, 1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
  li x\n, 0
.endr
