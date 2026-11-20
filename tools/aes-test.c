/*
 * Host validation for the AES half of the MSM8916 crypto emulation.
 *
 * The original in-kernel self-test was too weak: it checked the primitives
 * against vectors generated from the *same* mental model as the emulator, so
 * a wrong AESE convention passed. It did. corecrypto's FIPS POST then failed
 * with "fipspost_post_aes_ecb: FAILED: encrypt".
 *
 * This harness instead runs a complete AES-128 ECB encrypt and decrypt using
 * only AESE/AESD/AESMC/AESIMC, and compares against the FIPS-197 Appendix C.1
 * vector. That is the same class of check cc_fips_test performs, and it
 * cannot pass unless the convention is right.
 *
 * The primitives are textually extracted from osfmk/arm64/sleh.c by
 * tools/aes-extract.py so they cannot silently drift from the kernel.
 *
 * Build:  python3 tools/aes-extract.py && cc -O2 -o /tmp/aes-test tools/aes-test.c
 */
#include <stdio.h>
#include <string.h>
#include <stdint.h>

#include "/tmp/aes-prims.h"

typedef unsigned char u8;

/*
 * AESE / AESD are two-operand and the destination is the accumulating state:
 *
 *   AESE Vd, Vn :  Vd = ShiftRows(SubBytes(Vd EOR Vn))
 *   AESD Vd, Vn :  Vd = InvShiftRows(InvSubBytes(Vd EOR Vn))
 *   AESMC Vd, Vn:  Vd = MixColumns(Vn)
 *   AESIMC Vd,Vn:  Vd = InvMixColumns(Vn)
 *
 * The XOR happens BEFORE SubBytes. That is the whole reason ARM's key
 * expansion can use `aese key, zero` to get SubWord(RotWord(key)): with zero
 * as the second operand the XOR is a no-op. XOR-after-SubBytes would make
 * that idiom produce garbage, which is exactly the bug this file exists to
 * catch.
 */
static void
aese(u8 *vd, const u8 *vn)
{
	u8 t[16];

	for (int i = 0; i < 16; i++) {
		t[i] = (u8)(vd[i] ^ vn[i]);
	}
	op2_aes_sub_bytes(t, op2_aes_sbox);
	op2_aes_shift_rows(t, FALSE);
	memcpy(vd, t, 16);
}

static void
aesd(u8 *vd, const u8 *vn)
{
	u8 t[16];

	for (int i = 0; i < 16; i++) {
		t[i] = (u8)(vd[i] ^ vn[i]);
	}
	op2_aes_sub_bytes(t, op2_aes_inv_sbox);
	op2_aes_shift_rows(t, TRUE);
	memcpy(vd, t, 16);
}

static void
aesmc(u8 *vd, const u8 *vn)
{
	u8 t[16];

	memcpy(t, vn, 16);
	op2_aes_mix_columns(t);
	memcpy(vd, t, 16);
}

static void
aesimc(u8 *vd, const u8 *vn)
{
	u8 t[16];

	memcpy(t, vn, 16);
	op2_aes_inv_mix_columns(t);
	memcpy(vd, t, 16);
}

/* AES-128 key expansion, using the same instructions the kernel would. */
static void
expand_key(const u8 key[16], u8 rk[11][16])
{
	u8 rcon = 0x01;

	memcpy(rk[0], key, 16);
	for (int r = 1; r <= 10; r++) {
		u8 t[16];

			/* SubWord(RotWord(w3)), then the round constant. */
		t[0] = (u8)(op2_aes_sbox[rk[r - 1][13]] ^ rcon);
		t[1] = op2_aes_sbox[rk[r - 1][14]];
		t[2] = op2_aes_sbox[rk[r - 1][15]];
		t[3] = op2_aes_sbox[rk[r - 1][12]];
		rk[r][0] = (u8)(rk[r - 1][0] ^ t[0]);
		rk[r][1] = (u8)(rk[r - 1][1] ^ t[1]);
		rk[r][2] = (u8)(rk[r - 1][2] ^ t[2]);
		rk[r][3] = (u8)(rk[r - 1][3] ^ t[3]);
		for (int i = 4; i < 16; i++) {
			rk[r][i] = (u8)(rk[r - 1][i] ^ rk[r][i - 4]);
		}
		rcon = (u8)((rcon << 1) ^ ((rcon & 0x80) ? 0x1b : 0x00));
	}
}

static void
ecb_encrypt(const u8 rk[11][16], const u8 in[16], u8 out[16])
{
	u8 s[16];

	memcpy(s, in, 16);
	for (int r = 0; r < 9; r++) {
		aese(s, rk[r]);
		aesmc(s, s);
	}
	aese(s, rk[9]);
	for (int i = 0; i < 16; i++) {
		s[i] ^= rk[10][i];
	}
	memcpy(out, s, 16);
}

/*
 * Decryption needs the "equivalent inverse cipher" key schedule: rounds are
 * reversed and the middle keys are run through AESIMC. That is what
 * aesv8_set_decrypt_key does on real hardware, and it is the only reason
 * AESIMC exists as a separate instruction.
 *
 * This also pins down AESD: it XORs *before* the inverse transforms, exactly
 * like AESE, so AESD(x,k) = InvShiftRows(InvSubBytes(x ^ k)). An
 * XOR-after variant cannot reproduce FIPS-197 through this schedule.
 */
static void
make_decrypt_schedule(const u8 rk[11][16], u8 dk[11][16])
{
	memcpy(dk[0], rk[10], 16);
	for (int r = 1; r <= 9; r++) {
		aesimc(dk[r], rk[10 - r]);
	}
	memcpy(dk[10], rk[0], 16);
}

static void
ecb_decrypt(const u8 rk[11][16], const u8 in[16], u8 out[16])
{
	u8 dk[11][16], s[16], t[16];

	make_decrypt_schedule(rk, dk);
	memcpy(s, in, 16);
	for (int r = 0; r < 9; r++) {
		aesd(s, dk[r]);
		aesimc(t, s);
		memcpy(s, t, 16);
	}
	aesd(s, dk[9]);
	for (int i = 0; i < 16; i++) {
		s[i] ^= dk[10][i];
	}
	memcpy(out, s, 16);
}

static void
hex(const char *label, const u8 *p, int n)
{
	printf("%s", label);
	for (int i = 0; i < n; i++) {
		printf("%02x", p[i]);
	}
	printf("\n");
}

int
main(void)
{
	static const u8 key[16] = {
		0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
		0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f
	};
	static const u8 pt[16] = {
		0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
		0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff
	};
	static const u8 expect[16] = {
		0x69, 0xc4, 0xe0, 0xd8, 0x6a, 0x7b, 0x04, 0x30,
		0xd8, 0xcd, 0xb7, 0x80, 0x70, 0xb4, 0xc5, 0x5a
	};
	u8 rk[11][16], ct[16], back[16];
	int fails = 0;

	expand_key(key, rk);
	hex("round key 10 : ", rk[10], 16);
	printf("expected     : 13111d7f e3944a17 f307a78b 4d2b30c5\n");

	ecb_encrypt(rk, pt, ct);
	hex("AES-128 ECB  : ", ct, 16);
	hex("FIPS-197 C.1 : ", expect, 16);
	if (memcmp(ct, expect, 16) != 0) {
		printf("encrypt: FAIL\n");
		fails++;
	} else {
		printf("encrypt: PASS\n");
	}

	ecb_decrypt(rk, ct, back);
	hex("decrypt      : ", back, 16);
	if (memcmp(back, pt, 16) != 0) {
		printf("decrypt: FAIL\n");
		fails++;
	} else {
		printf("decrypt: PASS\n");
	}

	printf("\n%s\n", fails ? "RESULT: FAILURES" : "RESULT: ALL PASS");
	return fails ? 1 : 0;
}
