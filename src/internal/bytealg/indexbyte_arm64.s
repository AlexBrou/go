// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#include "textflag.h"

TEXT ·IndexByte(SB),NOSPLIT,$0-40
	MOVD	b_base+0(FP), R0
	MOVD	b_len+8(FP), R2
	MOVBU	c+24(FP), R1
	MOVD	$ret+32(FP), R8
	B	indexbytebody<>(SB)

TEXT ·IndexByteString(SB),NOSPLIT,$0-32
	MOVD	s_base+0(FP), R0
	MOVD	s_len+8(FP), R2
	MOVBU	c+16(FP), R1
	MOVD	$ret+24(FP), R8
	B	indexbytebody<>(SB)

// input:
//   R0: data
//   R1: byte to search
//   R2: data len
//   R8: address to put result
//
// MTE-safe variant: the original upstream code rounds R0 DOWN to a 32-byte
// boundary and over-reads up to 31 bytes before the buffer start, masking the
// extras off. That trick is safe per 4K page but unsafe under ARM MTE, which
// tags memory at 16-byte granularity — the pre-buffer bytes may belong to a
// different (possibly freed) allocation and trigger SEGV_MTESERR.
//
// This rewrite avoids any load outside [R0, R0+R2):
//   1. If R2 < 32, fall straight to a scalar loop.
//   2. Otherwise byte-scan the unaligned head until R0 is 32-byte aligned.
//   3. Run the SIMD loop only over full 32-byte chunks.
//   4. Byte-scan the tail (< 32 bytes).
TEXT indexbytebody<>(SB),NOSPLIT,$0
	CBZ	R2, fail
	MOVD	R0, R11			// R11 = original buffer pointer (for index calc)

	// Buffers < 32 bytes: skip SIMD entirely.
	CMP	$0x20, R2
	BLO	scalar_loop

	// Byte-scan the unaligned head until R0 is 32-byte aligned.
	// At most 31 iterations; since R2 >= 32 here, R2 stays >= 1 throughout.
	ANDS	$0x1f, R0, R9
	BEQ	simd_init
head_loop:
	MOVBU.P	1(R0), R7
	SUB	$1, R2, R2
	CMP	R1, R7
	BEQ	found_post	// match: R0 was post-incremented, fix in found_post
	ANDS	$0x1f, R0, R9
	BNE	head_loop

simd_init:
	// R10 = tail length (0..31), R12 = bytes in full 32-byte chunks.
	AND	$0x1f, R2, R10
	BIC	$0x1f, R2, R12
	CBZ	R12, scalar_loop	// no full chunks left; scan tail directly

	// Magic constant 0x40100401 used to compress per-byte match flags into
	// a 64-bit syndrome (one bit per byte). Same trick as upstream.
	MOVD	$0x40100401, R5
	VMOV	R1, V0.B16
	VMOV	R5, V5.S4
	MOVD	R0, R3			// R3 = SIMD cursor (32-byte aligned)

simd_loop:
	VLD1.P	(R3), [V1.B16, V2.B16]	// MTE-safe: R3 aligned, full 32 bytes in-buffer
	SUBS	$0x20, R12, R12
	VCMEQ	V0.B16, V1.B16, V3.B16
	VCMEQ	V0.B16, V2.B16, V4.B16
	// Fast "any match in this chunk?" check.
	VORR	V4.B16, V3.B16, V6.B16
	VADDP	V6.D2, V6.D2, V6.D2
	VMOV	V6.D[0], R6
	CBNZ	R6, simd_found
	BNE	simd_loop

	// No match in any full chunk; fall through to scalar tail.
	MOVD	R3, R0			// R0 = first unscanned byte (end of full chunks)
	MOVD	R10, R2			// R2 = remaining tail length
	B	scalar_loop

simd_found:
	// Compute full per-byte syndrome and locate the first set bit.
	VAND	V5.B16, V3.B16, V3.B16
	VAND	V5.B16, V4.B16, V4.B16
	VADDP	V4.B16, V3.B16, V6.B16	// 32 → 16 bytes
	VADDP	V6.B16, V6.B16, V6.B16	// 16 → 8 bytes
	VMOV	V6.D[0], R6
	RBIT	R6, R6
	SUB	$0x20, R3, R3		// rewind R3 to start of matched chunk
	CLZ	R6, R6
	ADD	R6>>1, R3, R0		// R0 = absolute match address
	B	found

scalar_loop:
	CBZ	R2, fail
scalar_inner:
	MOVBU.P	1(R0), R7
	SUB	$1, R2, R2
	CMP	R1, R7
	BEQ	found_post
	CBNZ	R2, scalar_inner

fail:
	MOVD	$-1, R0
	MOVD	R0, (R8)
	RET

// Match via byte-scan: R0 was post-incremented past the matched byte.
found_post:
	SUB	$1, R0, R0
found:
	SUB	R11, R0, R0
	MOVD	R0, (R8)
	RET
