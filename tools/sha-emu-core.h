/*
 * ARMv8 crypto SHA-1/SHA-2 instruction emulation core.
 *
 * Portable C, no kernel dependencies. Included verbatim into
 * xnu/osfmk/arm64/sleh.c and also compiled by tools/sha-emu-test.c so the
 * semantics can be fuzzed against QEMU's reference implementation on the
 * host before a single byte reaches the phone.
 *
 * Register layout: a 128-bit vector is four little-endian 32-bit words,
 * word 0 = bits 31:0. That is the AArch64 view and matches QEMU's
 * CR_ST_WORD(state, i) == state.words[i] on a little-endian host.
 */

#define OP2_SHA1C_BASE      0x5e000000u
#define OP2_SHA1P_BASE      0x5e001000u
#define OP2_SHA1M_BASE      0x5e002000u
#define OP2_SHA1SU0_BASE    0x5e003000u
#define OP2_SHA256H_BASE    0x5e004000u
#define OP2_SHA256H2_BASE   0x5e005000u
#define OP2_SHA256SU1_BASE  0x5e006000u
#define OP2_SHA3REG_MASK    0xffe0fc00u

#define OP2_SHA1H_BASE      0x5e280800u
#define OP2_SHA1SU1_BASE    0x5e281800u
#define OP2_SHA256SU0_BASE  0x5e282800u
#define OP2_SHA2REG_MASK    0xfffffc00u

#define OP2_ROL32(x, n)  (((x) << (n)) | ((x) >> (32 - (n))))
#define OP2_ROR32(x, n)  (((x) >> (n)) | ((x) << (32 - (n))))

/* QEMU: cho(x,y,z) = (x & (y ^ z)) ^ z */
static inline uint32_t op2_cho(uint32_t x, uint32_t y, uint32_t z)
{
	return (x & (y ^ z)) ^ z;
}

/* QEMU: par(x,y,z) = x ^ y ^ z */
static inline uint32_t op2_par(uint32_t x, uint32_t y, uint32_t z)
{
	return x ^ y ^ z;
}

/* QEMU: maj(x,y,z) = (x & y) | ((x | y) & z) */
static inline uint32_t op2_maj(uint32_t x, uint32_t y, uint32_t z)
{
	return (x & y) | ((x | y) & z);
}

static inline uint32_t op2_big_s0(uint32_t x)
{
	return OP2_ROR32(x, 2) ^ OP2_ROR32(x, 13) ^ OP2_ROR32(x, 22);
}

static inline uint32_t op2_big_s1(uint32_t x)
{
	return OP2_ROR32(x, 6) ^ OP2_ROR32(x, 11) ^ OP2_ROR32(x, 25);
}

static inline uint32_t op2_small_s0(uint32_t x)
{
	return OP2_ROR32(x, 7) ^ OP2_ROR32(x, 18) ^ (x >> 3);
}

static inline uint32_t op2_small_s1(uint32_t x)
{
	return OP2_ROR32(x, 17) ^ OP2_ROR32(x, 19) ^ (x >> 10);
}

/* SHA1C/P/M: one round of the SHA-1 working state, four times.
 *
 * d[0]=A d[1]=B d[2]=C d[3]=D, and n[0]=E is carried in the low word of
 * Vn. Vn is read but NOT written back; only Vd is. */
static void
op2_sha1_3reg(uint32_t d[4], const uint32_t n_in[4], const uint32_t m[4],
    int which)
{
	uint32_t n0 = n_in[0];

	for (int i = 0; i < 4; i++) {
		uint32_t f;
		uint32_t t;

		switch (which) {
		case 0:  f = op2_cho(d[1], d[2], d[3]); break;
		case 1:  f = op2_par(d[1], d[2], d[3]); break;
		default: f = op2_maj(d[1], d[2], d[3]); break;
		}

		t = f + OP2_ROL32(d[0], 5) + n0 + m[i];

		n0   = d[3];
		d[3] = d[2];
		d[2] = OP2_ROR32(d[1], 2);
		d[1] = d[0];
		d[0] = t;
	}
}

/* SHA256H: rounds 0..3 of a compression using Vn as {E,F,G,H}. */
static void
op2_sha256h(uint32_t d[4], uint32_t n[4], const uint32_t m[4])
{
	for (int i = 0; i < 4; i++) {
		uint32_t t = op2_cho(n[0], n[1], n[2]) + n[3] +
		    op2_big_s1(n[0]) + m[i];

		n[3] = n[2];
		n[2] = n[1];
		n[1] = n[0];
		n[0] = d[3] + t;

		t += op2_maj(d[0], d[1], d[2]) + op2_big_s0(d[0]);

		d[3] = d[2];
		d[2] = d[1];
		d[1] = d[0];
		d[0] = t;
	}
}

/* SHA256H2: the same rounds, but the outgoing E is seeded from Vn, which
 * makes it the "second half" form that folds in a saved hash. */
static void
op2_sha256h2(uint32_t d[4], const uint32_t n[4], const uint32_t m[4])
{
	for (int i = 0; i < 4; i++) {
		uint32_t t = op2_cho(d[0], d[1], d[2]) + d[3] +
		    op2_big_s1(d[0]) + m[i];

		d[3] = d[2];
		d[2] = d[1];
		d[1] = d[0];
		d[0] = n[3 - i] + t;
	}
}

/* SHA1SU0: XOR of the two 64-bit halves. Spelled word-wise; the pairing is
 * what makes it a 64-bit operation (see QEMU crypto_sha1su0). */
static void
op2_sha1su0(uint32_t d[4], const uint32_t n[4], const uint32_t m[4])
{
	uint32_t w0 = d[2] ^ d[0] ^ m[0];
	uint32_t w1 = d[3] ^ d[1] ^ m[1];
	uint32_t w2 = n[0] ^ d[2] ^ m[2];
	uint32_t w3 = n[1] ^ d[3] ^ m[3];

	d[0] = w0;
	d[1] = w1;
	d[2] = w2;
	d[3] = w3;
}

/* SHA1H: rotate the low word right by 2 and zero the rest. */
static void
op2_sha1h(uint32_t d[4], const uint32_t n[4])
{
	d[0] = OP2_ROR32(n[0], 2);
	d[1] = 0;
	d[2] = 0;
	d[3] = 0;
}

/* SHA1SU1: note d[3] consumes the *new* d[0], so the order matters. */
static void
op2_sha1su1(uint32_t d[4], const uint32_t n[4])
{
	d[0] = OP2_ROL32(d[0] ^ n[1], 1);
	d[1] = OP2_ROL32(d[1] ^ n[2], 1);
	d[2] = OP2_ROL32(d[2] ^ n[3], 1);
	d[3] = OP2_ROL32(d[3] ^ d[0], 1);
}

/* SHA256SU0: two rounds of the sigma0 half of the message schedule. */
static void
op2_sha256su0(uint32_t d[4], const uint32_t n[4])
{
	d[0] += op2_small_s0(d[1]);
	d[1] += op2_small_s0(d[2]);
	d[2] += op2_small_s0(d[3]);
	d[3] += op2_small_s0(n[0]);
}

/* SHA256SU1: the sigma1 half. d[2] and d[3] read the freshly written d[0]
 * and d[1], so this must stay in order. */
static void
op2_sha256su1(uint32_t d[4], const uint32_t n[4], const uint32_t m[4])
{
	d[0] += op2_small_s1(m[2]) + n[1];
	d[1] += op2_small_s1(m[3]) + n[2];
	d[2] += op2_small_s1(d[0]) + n[3];
	d[3] += op2_small_s1(d[1]) + m[0];
}

/*
 * Vector <-> word-array helpers. Written byte-wise so the layout is
 * endian-explicit and no strict-aliasing assumption is needed.
 */
static void
op2_sha_load(const unsigned char *q, uint32_t w[4])
{
	for (int i = 0; i < 4; i++) {
		w[i] = (uint32_t)q[i * 4] |
		    ((uint32_t)q[i * 4 + 1] << 8) |
		    ((uint32_t)q[i * 4 + 2] << 16) |
		    ((uint32_t)q[i * 4 + 3] << 24);
	}
}

static void
op2_sha_store(unsigned char *q, const uint32_t w[4])
{
	for (int i = 0; i < 4; i++) {
		q[i * 4]     = (unsigned char)w[i];
		q[i * 4 + 1] = (unsigned char)(w[i] >> 8);
		q[i * 4 + 2] = (unsigned char)(w[i] >> 16);
		q[i * 4 + 3] = (unsigned char)(w[i] >> 24);
	}
}

/*
 * Classify and execute one SHA instruction against 16-byte register
 * images. Returns 1 if the encoding was ours and *vd was updated, 0
 * otherwise. Pure: no PC or thread state involved, so the host harness
 * can drive it directly.
 */
static int
op2_sha_exec(unsigned char *vd, const unsigned char *vn,
    const unsigned char *vm, uint32_t instr)
{
	uint32_t d[4], n[4], m[4];
	uint32_t base3 = instr & OP2_SHA3REG_MASK;
	uint32_t base2 = instr & OP2_SHA2REG_MASK;
	int hit = 0;

	op2_sha_load(vd, d);
	op2_sha_load(vn, n);
	op2_sha_load(vm, m);

	if (base3 == OP2_SHA1C_BASE) {
		op2_sha1_3reg(d, n, m, 0);
		hit = 1;
	} else if (base3 == OP2_SHA1P_BASE) {
		op2_sha1_3reg(d, n, m, 1);
		hit = 1;
	} else if (base3 == OP2_SHA1M_BASE) {
		op2_sha1_3reg(d, n, m, 2);
		hit = 1;
	} else if (base3 == OP2_SHA1SU0_BASE) {
		op2_sha1su0(d, n, m);
		hit = 1;
	} else if (base3 == OP2_SHA256H_BASE) {
		op2_sha256h(d, n, m);
		hit = 1;
	} else if (base3 == OP2_SHA256H2_BASE) {
		op2_sha256h2(d, n, m);
		hit = 1;
	} else if (base3 == OP2_SHA256SU1_BASE) {
		op2_sha256su1(d, n, m);
		hit = 1;
	} else if (base2 == OP2_SHA1H_BASE) {
		op2_sha1h(d, n);
		hit = 1;
	} else if (base2 == OP2_SHA1SU1_BASE) {
		op2_sha1su1(d, n);
		hit = 1;
	} else if (base2 == OP2_SHA256SU0_BASE) {
		op2_sha256su0(d, n);
		hit = 1;
	}

	if (hit) {
		op2_sha_store(vd, d);
	}
	return hit;
}
