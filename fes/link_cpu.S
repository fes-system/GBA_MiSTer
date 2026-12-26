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

    /* Switch to normal mode. P1 sends two instructions from its cartridge.
     * P2 receives them into IWRAM. Neither instruction is in the BIOS. */
    and  r11, r2, #4
    cmp  r11, #0             /* P2 in BIOS can outrun P1 in cartridge */
    beq  prepare
wait_parent:
    ldrh r1, [r0, #8]
    tst  r1, #8              /* wait for P1 to leave multiplayer */
    bne  wait_parent
prepare:
    mov  r1, #0x5000         /* select writable SIODATA32 before loading */
    strh r1, [r0, #8]
    mov  r7, #2
    mov  r8, #0x03000000
    adr  r9, payload
transfer:
    mov  r1, #128
    strh r1, [r0, #0xe2]     /* acknowledge previous interrupt */
    cmp  r11, #0
    beq  send
    str  r7, [r0]
    ldr  r1, =0x5088         /* external serial clock */
    b    start
send:
    ldr  r1, [r9], #4
    str  r1, [r0]
    mov  r1, #48             /* allow P2 to arm its receiver */
delay:
    subs r1, r1, #1
    bne  delay
    ldr  r1, =0x5083         /* internal serial clock, 2 MHz */
start:
    strh r1, [r0, #8]
wait_word:
    ldrh r2, [r0, #0xe2]
    tst  r2, #128
    beq  wait_word
    ldr  r1, [r0]
    cmp  r11, #0
    strne r1, [r8], #4
    bne  next
    cmp  r1, r7
    bne  fail
next:
    subs r7, r7, #1
    bne  transfer
    cmp  r11, #0
    adreq r8, payload
    movne r8, #0x03000000
    mov  lr, pc
    mov  pc, r8

    /* Background colors make a successful exchange visible on a kit. */
    cmp  r11, #0
    moveq r2, #0x03e0        /* P1 green */
    movne r2, #0x7c00        /* P2 blue */
    b    display
fail:
    mov  r2, #31             /* bad reply, red */
display:
    mov  r0, #0x05000000
    strh r2, [r0]
    mov  r0, #0x04000000
    mov  r1, #0
    strh r1, [r0]
halt:
    b    halt
    .ltorg
    .org 0x180
payload:
    str  r4, [r5, #8]
    bx   lr
