# SPDX-License-Identifier: Apache-2.0
"""QR version 3-L byte mode reference model, mask 0."""

VERSION = 3
SIZE = 4 * VERSION + 17          # 29
N_DATA = 55                      # data codewords, 3-L
N_EC = 15                        # EC codewords, 3-L (one block)
MAX_LEN = 53                     # byte-mode capacity, 3-L
N_BITS = 8 * (N_DATA + N_EC)     # 560
ALIGN = 22                       # alignment pattern centre (row and column)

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
    cws.append(nib << 4)
    pad = [0xEC, 0x11]
    i = 0
    while len(cws) < N_DATA:
        cws.append(pad[i & 1])
        i += 1
    return cws[:N_DATA]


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

# Function patterns

def function_module(r, c):
    """0/1 for a function module, None for a data module."""
    n = SIZE

    def finder(lr, lc):
        if lr == 7 or lc == 7:
            return 0
        ring = lr in (0, 6) or lc in (0, 6)
        core = 2 <= lr <= 4 and 2 <= lc <= 4
        return 1 if (ring or core) else 0

    if r < 8 and c < 8:
        return finder(r, c)
    if r < 8 and c >= n - 8:
        return finder(r, n - 1 - c)
    if r >= n - 8 and c < 8:
        return finder(n - 1 - r, c)
    if r == 4 * VERSION + 9 and c == 8:
        return 1
    fb = lambda i: (FORMAT >> i) & 1
    if c == 8 and r <= 8 and r != 6:
        return fb(r if r < 6 else r - 1)
    if r == 8 and c <= 7 and c != 6:
        return fb(8 if c == 7 else 14 - c)
    if r == 8 and c >= n - 8:
        return fb(n - 1 - c)
    if c == 8 and r >= n - 7:
        return fb(r - (n - 15))
    if abs(r - ALIGN) <= 2 and abs(c - ALIGN) <= 2:
        d = max(abs(r - ALIGN), abs(c - ALIGN))
        return 1 if d != 1 else 0
    if r == 6 or c == 6:
        return 1 if ((c if r == 6 else r) % 2 == 0) else 0
    return None


def zigzag_order():
    """Data module positions in placement order (reference walk)."""
    order = []
    right = SIZE - 1
    while right >= 1:
        if right == 6:
            right = 5
        for vert in range(SIZE):
            for j in range(2):
                c = right - j
                up = ((right + 1) & 2) == 0
                r = SIZE - 1 - vert if up else vert
                if function_module(r, c) is None:
                    order.append((r, c))
        right -= 2
    return order


# Placement as implemented in hardware (qr_render.v)

BASE = [0, 40, 80, 110, 140, 191, 247, 303, 359, 415, 471, 495, 519, 543]


def data_index(r, c):
    if function_module(r, c) is not None:
        return None
    if c >= 7:
        j = (28 - c) >> 1
        left = c & 1
    else:
        j = 11 + ((5 - c) >> 1)
        left = 1 - (c & 1)
    up = (j & 1) == 0
    if j <= 1:
        s = 2 * ((28 - r) if up else (r - 9)) + left
    elif j <= 3:
        if up:
            t = 28 - r if r >= 25 else 23 - r
        else:
            t = r - 9 if r <= 19 else r - 14
        s = 2 * t + left
    elif j == 4:
        if r >= 25:
            s = 2 * (28 - r) + left
        elif r >= 20:
            s = 8 + (24 - r)
        elif r >= 7:
            s = 13 + 2 * (19 - r) + left
        else:
            s = 39 + 2 * (5 - r) + left
    elif j <= 9:
        t = (28 - r - (1 if r < 6 else 0)) if up else (r - (1 if r > 6 else 0))
        s = 2 * t + left
    else:
        s = 2 * ((20 - r) if up else (r - 9)) + left
    return BASE[j] + s


def matrix(text: bytes):
    cws = all_codewords(text)
    bits = [(cws[k >> 3] >> (7 - (k & 7))) & 1 for k in range(N_BITS)]
    m = [[0] * SIZE for _ in range(SIZE)]
    for r in range(SIZE):
        for c in range(SIZE):
            f = function_module(r, c)
            if f is not None:
                m[r][c] = f
            else:
                k = data_index(r, c)
                b = bits[k] if k < N_BITS else 0
                m[r][c] = b ^ (1 if (r + c) % 2 == 0 else 0)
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

    order = zigzag_order()
    assert len(order) == 567, len(order)
    for k, (r, c) in enumerate(order):
        assert data_index(r, c) == k, ((r, c), data_index(r, c), k)

    for t in [b"A", b"HELLO", b"https://tinytapeout.com/runs/qr",
              b"The quick brown fox jumps over the lazy dog 123456789"]:
        res = zxingcpp.read_barcodes(to_image(matrix(t)))
        assert [r.text for r in res] == [t.decode()], (t, res)
        print(f"ok {len(t):2d} {t!r}")
    print("GEN =", " ".join(f"{g:02x}" for g in GEN), "FORMAT =", hex(FORMAT))
