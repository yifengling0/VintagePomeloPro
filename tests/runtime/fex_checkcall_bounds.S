/* AArch64 ELF test fixture. Append the CheckCall function from the actual
 * FEX Module.S, from .global "CheckCall" through its ret. Link with
 * clang --target=aarch64-linux-ohos -nostdlib -static -Wl,--no-relax.
 * Sentinel slots make a wrong index observable without an invalid read.
 * Exit bits 0..3 represent below-base, last, equal, above with clean padding.
 * Bits 4..7 repeat with a nonzero word next to the 32-bit size field. */
.data
.p2align 3
NtDllBase: .quad 0x10000
NtDllRedirectionLUT: .quad entries
NtDllRedirectionLUTSize: .word 4
padding: .word 0
entries: .word 0x10, 0x20, 0x30, 0x40, 0x50, 0x60

.text
.macro probe off, expected, bit
    mov x11, #0x10000
    add x11, x11, #\off
    bl CheckCall
    mov x12, #0x10000
    add x12, x12, #\expected
    cmp x11, x12
    cset x12, ne
    orr x0, x0, x12, lsl #\bit
.endm

.global _start
_start:
    mov x0, #0
    probe -1, -1, 0
    probe 3, 0x40, 1
    probe 4, 4, 2
    probe 5, 5, 3
    adrp x13, padding
    mov w12, #1
    str w12, [x13, #:lo12:padding]
    probe -1, -1, 4
    probe 3, 0x40, 5
    probe 4, 4, 6
    probe 5, 5, 7
    mov x8, #93
    svc #0
