# SPDX-License-Identifier: Apache-2.0
"""QR version 1-L byte mode reference model, mask 0."""

SIZE = 21
N_DATA = 19   # data codewords for 1-L
N_EC = 7      # EC codewords for 1-L
MAX_LEN = 17  # byte-mode capacity of 1-L

# GF(256), poly 0x11D

def gf_mul(a, b):
    r = 0
    for _ in range(8):
        if b & 1:
            r ^= a
        b >>= 1
        a <<= 1
        if a & 0x100:
            a ^= 0x11D
    return r


def rs_generator(n):
    g = [1]
    root = 1
    for _ in range(n):
        g = [c1 ^ c2 for c1, c2 in zip(g + [0], [0] + [gf_mul(c, root) for c in g])]
        root = gf_mul(root, 2)
    return g[1:]


GEN = rs_generator(N_EC)


def rs_ec(data):
    ec = [0] * N_EC
    for d in data:
        fb = d ^ ec[0]
        ec = ec[1:] + [0]
        for i in range(N_EC):
            ec[i] ^= gf_mul(fb, GEN[i])
    return ec


# Codewords

def data_codewords(text: bytes):
    text = text[:MAX_LEN]
    n = len(text)
    cws = [0x40 | (n >> 4)]
    nib = n & 0xF
    for ch in text:
        cws.append((nib << 4) | (ch >> 4))
        nib = ch & 0xF
    cws.append(nib << 4)  # 4-bit terminator
    pad = [0xEC, 0x11]
    i = 0
    while len(cws) < N_DATA:
        cws.append(pad[i & 1])
        i += 1
    return cws


def all_codewords(text: bytes):
    d = data_codewords(text)
    return d + rs_ec(d)


# Format information

def format_bits(mask=0):
    data = (0b01 << 3) | mask
    rem = data
    for _ in range(10):
        rem = (rem << 1) ^ ((rem >> 9) * 0x537)
    return ((data << 10) | rem) ^ 0x5412


FORMAT = format_bits(0)

# Placement

def data_index(r, c):
    """Codeword stream bit index of data module (r, c), None if function module."""
    if c >= 7:
        j = (20 - c) >> 1
        left = (c & 1) == 1
    elif c == 6:
        return None
    else:
        j = 7 + ((5 - c) >> 1)
        left = (c & 1) == 0
    up = (j & 1) == 0
    if j <= 3:
        if r < 9:
            return None
        s = (20 - r) if up else (r - 9)
        base = 24 * j
    elif j <= 5:
        if r == 6:
            return None
        if up:
            s = 20 - r - (1 if r < 6 else 0)
        else:
            s = r - (1 if r > 6 else 0)
        base = 96 if j == 4 else 136
    else:
        if r < 9 or r > 12:
            return None
        s = (12 - r) if up else (r - 9)
        base = 176 + 8 * (j - 6)
    return base + 2 * s + (1 if left else 0)


def function_module(r, c):
    def finder(lr, lc):
        if lr == 7 or lc == 7:
            return 0  # separator
        ring = lr in (0, 6) or lc in (0, 6)
        core = 2 <= lr <= 4 and 2 <= lc <= 4
        return 1 if (ring or core) else 0

    if r < 8 and c < 8:
        return finder(r, c)
    if r < 8 and c >= 13:
        return finder(r, 20 - c)
    if r >= 13 and c < 8:
        return finder(20 - r, c)
    if r == 13 and c == 8:
        return 1  # dark module
    # format info
    fb = lambda i: (FORMAT >> i) & 1
    if c == 8 and r <= 8 and r != 6:
        return fb(r if r < 6 else r - 1)  # rows 0-5 -> bits 0-5, 7->6, 8->7
    if r == 8 and c <= 7 and c != 6:
        return fb(8 if c == 7 else 14 - c)  # col 7 -> 8, cols 5..0 -> 9..14
    if r == 8 and c >= 13:
        return fb(20 - c)  # cols 20..13 -> bits 0..7
    if c == 8 and r >= 14:
        return fb(r - 6)  # rows 14..20 -> bits 8..14
    if r == 6 or c == 6:
        return 1 if ((r if c == 6 else c) % 2 == 0) else 0  # timing
    return None


def matrix(text: bytes):
    cws = all_codewords(text)
    bits = [(cws[k >> 3] >> (7 - (k & 7))) & 1 for k in range(208)]
    m = [[0] * SIZE for _ in range(SIZE)]
    for r in range(SIZE):
        for c in range(SIZE):
            f = function_module(r, c)
            if f is not None:
                m[r][c] = f
            else:
                m[r][c] = bits[data_index(r, c)] ^ (1 if (r + c) % 2 == 0 else 0)
    return m


def to_image(m, scale=8, quiet=4):
    from PIL import Image
    n = SIZE + 2 * quiet
    im = Image.new("L", (n * scale, n * scale), 255)
    for r in range(SIZE):
        for c in range(SIZE):
            if m[r][c]:
                x, y = (c + quiet) * scale, (r + quiet) * scale
                im.paste(0, (x, y, x + scale, y + scale))
    return im


if __name__ == "__main__":
    import zxingcpp

    idx = sorted(data_index(r, c) for r in range(SIZE) for c in range(SIZE)
                 if function_module(r, c) is None)
    assert idx == list(range(208)), "placement map is not a bijection"

    for t in [b"A", b"HELLO", b"tinytapeout.com", b"0123456789ABCDEFG"]:
        res = zxingcpp.read_barcodes(to_image(matrix(t)))
        assert [r.text for r in res] == [t.decode()], (t, res)
        print(f"ok {t!r}")
    print("GEN =", [hex(g) for g in GEN], "FORMAT =", hex(FORMAT))
