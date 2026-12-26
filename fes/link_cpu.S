/* SPDX-License-Identifier: GPL-3.0-or-later
 * Local two-player diagnostic. No external BIOS, cartridge, or boot logo.
 * The two machines run the same code. P1 holds A, P2 holds B. */
.syntax unified
.arm
.cpu arm7tdmi
.text
.global _start
_start:
    mov  r0, pc
    cmp  r0, #0x08000000
    bhs  app
    mov  r0, #0x08000000
    ldr  r1, [r0]            /* cartridge probe from the diagnostic BIOS */
    cmp  r1, #0x10000        /* two successive halfword addresses on open bus */
    movne pc, r0             /* start cartridge if present */
app:
    ldr  r0, =0x04000120
    mov  r1, #0
    strh r1, [r0, #20]       /* RCNT selects serial mode */
    ldrh r1, [r0, #16]       /* KEYINPUT */
    and  r1, r1, #3
    orr  r1, r1, #0x5a00
    strh r1, [r0, #10]       /* SIOMLT_SEND */
    ldr  r3, =0x6003         /* multiplayer, serial IRQ, 115200 baud */
    strh r3, [r0, #8]
ready:
    ldrh r2, [r0, #8]
    tst  r2, #8
    beq  ready
    tst  r2, #4              /* SI indicates P2 */
    bne  finish
    orr  r3, r3, #128
    strh r3, [r0, #8]
finish:
    ldrh r2, [r0, #0xe2]     /* IF */
    tst  r2, #128
    beq  finish
    ldr  r4, [r0]            /* SIOMULTI0 and SIOMULTI1 */
    ldrh r2, [r0, #8]
    mov  r5, #0x02000000
    str  r4, [r5]
    str  r2, [r5, #4]
halt:
    b    halt
    .ltorg
