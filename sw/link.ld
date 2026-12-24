/* One 64 KB RAM at 0x80000000, the address where Spike and riscv-arch-test put RAM.
   Must match MEM_BASE / MEM_ADDR_BITS in the Makefile and dv/tb/tb_firmware.v.
   The core has separate instruction and data memories; both load the same image. */
ENTRY(_start)

MEMORY
{
    ram (rwx) : ORIGIN = 0x80000000, LENGTH = 64K
}

SECTIONS
{
    .text :
    {
        *(.text.init)       /* _start must come first: the core resets to 0x80000000 */
        *(.text .text.*)
        *(.rodata .rodata.* .srodata .srodata.*)
    } > ram

    /* Spike looks up the tohost symbol in the ELF and polls it */
    .tohost : ALIGN(64) { *(.tohost) } > ram

    .data : ALIGN(4) { *(.data .data.* .sdata .sdata.*) } > ram

    /* Not in the image: relies on the memories starting out as zero */
    .bss (NOLOAD) : ALIGN(4) { *(.bss .bss.* .sbss .sbss.* COMMON) } > ram
    _end = .;

    _stack_top = ORIGIN(ram) + LENGTH(ram);
    ASSERT(_stack_top - _end >= 4K, "less than 4 KB left for the stack")

    /DISCARD/ : { *(.note.GNU-stack) }
}
