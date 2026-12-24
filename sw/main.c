// Self-checking firmware. start.s writes 1 (pass) to tohost after main returns,
// and ignores main's return value, so a failed check writes its own fail code:
// tohost = (n << 1) | 1 for test n, and the testbench stops right there.
extern volatile unsigned int tohost; // defined in start.s

static void fail(unsigned int n) {
    tohost = (n << 1) | 1;
    while (1) {} // never reached: the testbench stops on the tohost store
}

int main() {
    // Test 1: add
    int a = 10;
    int b = 20;
    if (a + b != 30) fail(1);

    // Test 2: sb/sh only change the addressed bytes (gcc compiles these to sb/sh)
    volatile unsigned int w = 0xDEADBEEF;
    volatile unsigned char  *bytes = (volatile unsigned char *)&w;
    volatile unsigned short *halfs = (volatile unsigned short *)&w;
    bytes[1] = 0xCD;   // sb: byte 1     -> 0xDEADCDEF
    halfs[1] = 0xABCD; // sh: bytes 3:2  -> 0xABCDCDEF
    if (w != 0xABCDCDEF) fail(2);

    // Test 3: lb/lbu/lh/lhu sign vs zero extension, read back from w = 0xABCDCDEF.
    // Inline asm, because at -O0 gcc reads signed chars/shorts with lbu/lhu and
    // sign-extends with slli/srai, so plain C would never execute lb/lh.
    unsigned int v;
    asm volatile("lb  %0, 3(%1)" : "=r"(v) : "r"(&w)); if (v != 0xFFFFFFAB) fail(3);
    asm volatile("lbu %0, 3(%1)" : "=r"(v) : "r"(&w)); if (v != 0x000000AB) fail(3);
    asm volatile("lh  %0, 0(%1)" : "=r"(v) : "r"(&w)); if (v != 0xFFFFCDEF) fail(3);
    asm volatile("lhu %0, 0(%1)" : "=r"(v) : "r"(&w)); if (v != 0x0000CDEF) fail(3);

    return 0;
}
