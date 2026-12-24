/* riscv-arch-test programs: same base address as sw/link.ld, but 2 MB, because jal-01 jumps
   across 1.7 MB. The size must match MEM_ADDR_BITS in run_arch_test.py. */
OUTPUT_ARCH(riscv)
ENTRY(rvtest_entry_point)

MEMORY
{
    RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 2M
}

SECTIONS
{
    .text.init : { *(.text.init) } > RAM   /* first: the core starts fetching at 0x80000000 */
    .text      : { *(.text .text.*) } > RAM
    .tohost ALIGN(64) : { *(.tohost) } > RAM
    .data ALIGN(16)   : { *(.data .data.*) } > RAM
    .bss       : { *(.bss .bss.*) } > RAM
}
