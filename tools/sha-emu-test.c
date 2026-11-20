/*
 * Host validation for tools/sha-emu-core.h.
 *
 * Two independent checks:
 *
 *   1. Fuzz every instruction against a reference reimplementation written
 *      straight from QEMU's target/arm/tcg/crypto_helper.c. QEMU models these
 *      instructions for TCG and is the de-facto spec here. This proves the
 *      kernel emulation is faithful, including all the sequencing subtleties
 *      (SHA1SU1 reading the new d[0], SHA256SU1 reading the new d[0]/d[1]).
 *
 *   2. Run a complete SHA-256 compression of "abc" using ONLY the emulated
 *      instructions, and compare against the published digest. Faithfulness
 *      to QEMU does not by itself prove the family composes into real SHA-256,
 *      so this closes that gap.
 *
 * Build:  cc -O2 -o /tmp/sha-emu-test tools/sha-emu-test.c
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>

typedef unsigned char u8;
typedef uint32_t u32;

#include "sha-emu-core.h"

/* ------------------------------------------------------------------ */
/* Reference: transcribed from QEMU crypto_helper.c                    */
/* ------------------------------------------------------------------ */

static u32 q_rol(u32 x, int n) { return (x << n) | (x >> (32 - n)); }
static u32 q_ror(u32 x, int n) { return (x >> n) | (x << (32 - n)); }
static u32 q_cho(u32 x, u32 y, u32 z) { return (x & (y ^ z)) ^ z; }
static u32 q_par(u32 x, u32 y, u32 z) { return x ^ y ^ z; }
static u32 q_maj(u32 x, u32 y, u32 z) { return (x & y) | ((x | y) & z); }
static u32 q_S0(u32 x) { return q_ror(x, 2) ^ q_ror(x, 13) ^ q_ror(x, 22); }
static u32 q_S1(u32 x) { return q_ror(x, 6) ^ q_ror(x, 11) ^ q_ror(x, 25); }
static u32 q_s0(u32 x) { return q_ror(x, 7) ^ q_ror(x, 18) ^ (x >> 3); }
static u32 q_s1(u32 x) { return q_ror(x, 17) ^ q_ror(x, 19) ^ (x >> 10); }

/* crypto_sha1_3reg: writes only rd. */
static void
ref_sha1_3reg(u32 d[4], const u32 n_in[4], const u32 m[4], int which)
{
	u32 n[4] = { n_in[0], n_in[1], n_in[2], n_in[3] };

	for (int i = 0; i < 4; i++) {
		u32 f = which == 0 ? q_cho(d[1], d[2], d[3]) :
		    which == 1 ? q_par(d[1], d[2], d[3]) :
		    q_maj(d[1], d[2], d[3]);
		u32 t = f + q_rol(d[0], 5) + n[0] + m[i];

		n[0] = d[3];
		d[3] = d[2];
		d[2] = q_ror(d[1], 2);
		d[1] = d[0];
		d[0] = t;
	}
}

static void
ref_sha1h_out(u32 d[4], const u32 m[4])
{
	d[0] = q_ror(m[0], 2);
	d[1] = d[2] = d[3] = 0;
}

static void
ref_sha1su1(u32 d[4], const u32 m[4])
{
	d[0] = q_rol(d[0] ^ m[1], 1);
	d[1] = q_rol(d[1] ^ m[2], 1);
	d[2] = q_rol(d[2] ^ m[3], 1);
	d[3] = q_rol(d[3] ^ d[0], 1);
}

/* crypto_sha1su0 works on 64-bit halves; reproduce that exactly. */
static void
ref_sha1su0(u32 d[4], const u32 n[4], const u32 m[4])
{
	uint64_t lo = (uint64_t)d[0] | ((uint64_t)d[1] << 32);
	uint64_t hi = (uint64_t)d[2] | ((uint64_t)d[3] << 32);
	uint64_t nlo = (uint64_t)n[0] | ((uint64_t)n[1] << 32);
	uint64_t mlo = (uint64_t)m[0] | ((uint64_t)m[1] << 32);
	uint64_t mhi = (uint64_t)m[2] | ((uint64_t)m[3] << 32);
	uint64_t d0 = hi ^ lo ^ mlo;
	uint64_t d1 = nlo ^ hi ^ mhi;

	d[0] = (u32)d0;
	d[1] = (u32)(d0 >> 32);
	d[2] = (u32)d1;
	d[3] = (u32)(d1 >> 32);
}

static void
ref_sha256h(u32 d[4], u32 n[4], const u32 m[4])
{
	for (int i = 0; i < 4; i++) {
		u32 t = q_cho(n[0], n[1], n[2]) + n[3] + q_S1(n[0]) + m[i];

		n[3] = n[2];
		n[2] = n[1];
		n[1] = n[0];
		n[0] = d[3] + t;

		t += q_maj(d[0], d[1], d[2]) + q_S0(d[0]);

		d[3] = d[2];
		d[2] = d[1];
		d[1] = d[0];
		d[0] = t;
	}
}

static void
ref_sha256h2(u32 d[4], const u32 n[4], const u32 m[4])
{
	for (int i = 0; i < 4; i++) {
		u32 t = q_cho(d[0], d[1], d[2]) + d[3] + q_S1(d[0]) + m[i];

		d[3] = d[2];
		d[2] = d[1];
		d[1] = d[0];
		d[0] = n[3 - i] + t;
	}
}

static void
ref_sha256su0(u32 d[4], const u32 m[4])
{
	d[0] += q_s0(d[1]);
	d[1] += q_s0(d[2]);
	d[2] += q_s0(d[3]);
	d[3] += q_s0(m[0]);
}

static void
ref_sha256su1(u32 d[4], const u32 n[4], const u32 m[4])
{
	d[0] += q_s1(m[2]) + n[1];
	d[1] += q_s1(m[3]) + n[2];
	d[2] += q_s1(d[0]) + n[3];
	d[3] += q_s1(d[1]) + m[0];
}

/* ------------------------------------------------------------------ */
/* Fuzz driver                                                         */
/* ------------------------------------------------------------------ */

static uint64_t rng_state = 0x243f6a8885a308d3ULL;

static u32
rnd(void)
{
	rng_state ^= rng_state << 13;
	rng_state ^= rng_state >> 7;
	rng_state ^= rng_state << 17;
	return (u32)(rng_state >> 16);
}

static void
mkreg(u8 *q, u32 *w)
{
	for (int i = 0; i < 4; i++) {
		w[i] = rnd();
		q[i * 4]     = (u8)w[i];
		q[i * 4 + 1] = (u8)(w[i] >> 8);
		q[i * 4 + 2] = (u8)(w[i] >> 16);
		q[i * 4 + 3] = (u8)(w[i] >> 24);
	}
}

struct enc {
	const char *name;
	u32         instr;
	int         kind;   /* 0 = 3reg, 1 = 2reg, 2 = 2reg src is vm */
};

int
main(void)
{
	static const struct enc encs[] = {
		{ "SHA1C",     0x5e000000u, 0 },
		{ "SHA1P",     0x5e001000u, 0 },
		{ "SHA1M",     0x5e002000u, 0 },
		{ "SHA1SU0",   0x5e003000u, 0 },
		{ "SHA256H",   0x5e004000u, 0 },
		{ "SHA256H2",  0x5e005000u, 0 },
		{ "SHA256SU1", 0x5e006000u, 0 },
		{ "SHA1H",     0x5e280800u, 1 },
		{ "SHA1SU1",   0x5e281800u, 1 },
		{ "SHA256SU0", 0x5e282800u, 1 },
	};
	int fails = 0;

	for (unsigned e = 0; e < sizeof(encs) / sizeof(encs[0]); e++) {
		/* Three-register forms put Rm at 20:16; the two-register forms
		 * have bits 20:16 as part of the fixed encoding, so only Rn
		 * and Rd may be OR'd in there. */
		u32 instr = encs[e].kind == 0
		    ? encs[e].instr | (4u << 16) | (3u << 5) | 2u
		    : encs[e].instr | (3u << 5) | 2u;

		for (int iter = 0; iter < 20000; iter++) {
			u8 vd[16], vn[16], vm[16], got[16];
			u32 dw[4], nw[4], mw[4], ew[4];

			mkreg(vd, dw);
			mkreg(vn, nw);
			mkreg(vm, mw);
			memcpy(got, vd, 16);
			memcpy(ew, dw, 16);

			switch (e) {
			case 0: ref_sha1_3reg(ew, nw, mw, 0); break;
			case 1: ref_sha1_3reg(ew, nw, mw, 1); break;
			case 2: ref_sha1_3reg(ew, nw, mw, 2); break;
			case 3: ref_sha1su0(ew, nw, mw); break;
			case 4: ref_sha256h(ew, nw, mw); break;
			case 5: ref_sha256h2(ew, nw, mw); break;
			case 6: ref_sha256su1(ew, nw, mw); break;
			case 7: ref_sha1h_out(ew, nw); break;
			case 8: ref_sha1su1(ew, nw); break;
			default: ref_sha256su0(ew, nw); break;
			}

			if (!op2_sha_exec(got, vn, vm, instr)) {
				printf("FAIL %s: encoding not recognised\n",
				    encs[e].name);
				fails++;
				break;
			}
			if (memcmp(got, ew, 16) != 0) {
				printf("FAIL %s mismatch\n  want %08x %08x %08x %08x\n"
				    "  got  ", encs[e].name,
				    ew[0], ew[1], ew[2], ew[3]);
				for (int i = 0; i < 4; i++) {
					printf("%08x ", (u32)got[i * 4] |
					    ((u32)got[i * 4 + 1] << 8) |
					    ((u32)got[i * 4 + 2] << 16) |
					    ((u32)got[i * 4 + 3] << 24));
				}
				printf("\n");
				fails++;
				break;
			}
		}
		printf("%-10s fuzz %s\n", encs[e].name, fails ? "FAIL" : "ok");
	}

	/* -------------------------------------------------------------- */
	/* End-to-end SHA-256("abc") using only the emulated instructions  */
	/* -------------------------------------------------------------- */
	{
		static const u8 blk[64] = {
			'a', 'b', 'c', 0x80
		};
		static const u32 h0[8] = {
			0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
			0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
		};
		u8 q0[16], q1[16];
		u8 v[4][16];

		/* Build the padded block: message, 0x80, length in bits = 24. */
		u8 block[64];
		memset(block, 0, sizeof(block));
		memcpy(block, blk, 4);
		block[63] = 24;

		/* q0 = {A,B,C,D}, q1 = {E,F,G,H}, q2 = saved pre-round ABCD.
		 *
		 * The real idiom needs both halves: SHA256H updates ABCD from
		 * EFGH, and SHA256H2 updates EFGH from the *saved* ABCD. Neither
		 * instruction writes its Vn, so the caller has to snapshot
		 * ABCD before SHA256H clobbers it. */
		u8 q2[16];
		for (int i = 0; i < 4; i++) {
			u32 a = h0[i], e = h0[i + 4];
			q0[i * 4] = (u8)a; q0[i * 4 + 1] = (u8)(a >> 8);
			q0[i * 4 + 2] = (u8)(a >> 16); q0[i * 4 + 3] = (u8)(a >> 24);
			q1[i * 4] = (u8)e; q1[i * 4 + 1] = (u8)(e >> 8);
			q1[i * 4 + 2] = (u8)(e >> 16); q1[i * 4 + 3] = (u8)(e >> 24);
		}
		memcpy(q2, q0, 16);

		/* W[0..15] as four vectors, big-endian words. */
		for (int g = 0; g < 4; g++) {
			for (int i = 0; i < 4; i++) {
				const u8 *p = block + (g * 4 + i) * 4;
				v[g][i * 4]     = p[3];
				v[g][i * 4 + 1] = p[2];
				v[g][i * 4 + 2] = p[1];
				v[g][i * 4 + 3] = p[0];
			}
		}

		/* SHA-256 round constants.
		 *
		 * The ARM helpers have no K term: real ARMv8 code pre-adds
		 * K[t..t+3] into the message vector before each SHA256H. That
		 * is a compiler-side trick, so the test driver has to do it
		 * too -- and into a scratch vector, because the schedule
		 * vectors must keep the pure W values. */
		static const u32 K[64] = {
			0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
			0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
			0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
			0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
			0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
			0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
			0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
			0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
			0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
			0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
			0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
			0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
			0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
			0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
			0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
			0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
		};
		u8 rv[16];

		/* One 4-round group: K is folded into a scratch copy of W. */
#define H(V, G) do {                                                  \
		u32 _w[4], _k[4];                                         \
		op2_sha_load((V), _w);                                    \
		for (int _i = 0; _i < 4; _i++)                            \
			_k[_i] = _w[_i] + K[(G) * 4 + _i];                \
		op2_sha_store(rv, _k);                                    \
		memcpy(q2, q0, 16);                                       \
		op2_sha_exec(q0, q1, rv,                                  \
		    0x5e004000u | (4u << 16) | (3u << 5) | 2u);           \
		op2_sha_exec(q1, q2, rv,                                  \
		    0x5e005000u | (4u << 16) | (3u << 5) | 2u);           \
	} while (0)

		for (int g = 0; g < 4; g++) {
			H(v[g], g);
		}
		/* Remaining 12 groups: schedule in place, window slides by one. */
		for (int g = 4; g < 16; g++) {
			u8 *a = v[g & 3], *b = v[(g + 1) & 3];
			u8 *c = v[(g + 2) & 3], *d = v[(g + 3) & 3];
			op2_sha_exec(a, b, a, 0x5e282800u | (3u << 5) | 2u);  /* su0 */
			op2_sha_exec(a, c, d, 0x5e006000u | (4u << 16) | (3u << 5) | 2u); /* su1 */
			H(a, g);
		}

		u32 out[8];
		for (int i = 0; i < 4; i++) {
			u32 a = (u32)q0[i * 4] | ((u32)q0[i * 4 + 1] << 8) |
			    ((u32)q0[i * 4 + 2] << 16) | ((u32)q0[i * 4 + 3] << 24);
			u32 e = (u32)q1[i * 4] | ((u32)q1[i * 4 + 1] << 8) |
			    ((u32)q1[i * 4 + 2] << 16) | ((u32)q1[i * 4 + 3] << 24);
			out[i] = h0[i] + a;
			out[i + 4] = h0[i + 4] + e;
		}

		printf("\nSHA-256(\"abc\") = ");
		for (int i = 0; i < 8; i++) {
			printf("%08x", out[i]);
		}
		printf("\n");
		printf("expected        = ba7816bf8f01cfea414140de5dae2223"
		    "b00361a396177a9cb410ff61f20015ad\n");

		if (out[0] == 0xba7816bf && out[1] == 0x8f01cfea &&
		    out[2] == 0x414140de && out[3] == 0x5dae2223 &&
		    out[4] == 0xb00361a3 && out[5] == 0x96177a9c &&
		    out[6] == 0xb410ff61 && out[7] == 0xf20015ad) {
			printf("end-to-end: PASS\n");
		} else {
			printf("end-to-end: FAIL\n");
			fails++;
		}
#undef H
	}

	/* -------------------------------------------------------------- */
	/* Negative: nothing else may be mistaken for a SHA instruction    */
	/* -------------------------------------------------------------- */
	{
		static const u32 not_sha[] = {
			0x4e284800u,   /* AESE  */
			0x4e285800u,   /* AESD  */
			0x4e286800u,   /* AESMC */
			0x4e287800u,   /* AESIMC */
			0x5e000000u | 0x800u,  /* SHA1C base with bit 11 set */
			0x5e2c0800u,   /* SHA1H base with bits 20:16 altered */
			0xd503201fu,   /* NOP   */
			0x910003fdu,   /* mov x29, sp */
			0x00000000u,   /* udf   */
		};
		u8 d[16], n[16], m[16];
		u32 w[4];

		for (unsigned i = 0; i < sizeof(not_sha) / sizeof(not_sha[0]); i++) {
			mkreg(d, w); mkreg(n, w); mkreg(m, w);
			if (op2_sha_exec(d, n, m, not_sha[i])) {
				printf("FAIL: 0x%08x wrongly claimed as SHA\n",
				    not_sha[i]);
				fails++;
			}
		}
		printf("negative   %s\n", fails ? "FAIL" : "ok");
	}

	printf("\n%s\n", fails ? "RESULT: FAILURES" : "RESULT: ALL PASS");
	return fails ? 1 : 0;
}
