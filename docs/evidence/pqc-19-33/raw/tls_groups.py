#!/usr/bin/env python3
# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: tls_groups.py
# Author.....: Stefan Oehrli (oes), stefan.oehrli@oradba.ch
# Date.......: 2026.12.09
# Revision...: v0.1.0
# Purpose....: Read a tcpdump pcap and print, per TCP stream, the TLS handshake
#              in cleartext: ClientHello (versions, supported_groups, key_share
#              groups), ServerHello (version, cipher, selected key_share group,
#              HelloRetryRequest) and, for TLS 1.2, the ECDHE curve from the
#              ServerKeyExchange. Standard library only.
# Usage......: python3 -I tls_groups.py capture.pcap [...]
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------
"""Print the TLS key-exchange groups of every handshake in a pcap file."""
import struct
import sys

GROUPS = {
    0x0017: "secp256r1", 0x0018: "secp384r1", 0x0019: "secp521r1",
    0x001D: "x25519", 0x001E: "x448",
    0x0100: "ffdhe2048", 0x0101: "ffdhe3072", 0x0102: "ffdhe4096",
    0x0103: "ffdhe6144", 0x0104: "ffdhe8192",
    0x0200: "MLKEM512", 0x0201: "MLKEM768", 0x0202: "MLKEM1024",
    0x11EB: "SecP256r1MLKEM768", 0x11EC: "X25519MLKEM768",
    0x11ED: "SecP384r1MLKEM1024",
}
VERSIONS = {0x0301: "1.0", 0x0302: "1.1", 0x0303: "1.2", 0x0304: "1.3"}
SUITES = {
    0x1301: "TLS_AES_128_GCM_SHA256", 0x1302: "TLS_AES_256_GCM_SHA384",
    0x1303: "TLS_CHACHA20_POLY1305_SHA256",
    0xC02B: "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256",
    0xC02C: "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384",
    0xC02F: "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
    0xC030: "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
    0x009C: "TLS_RSA_WITH_AES_128_GCM_SHA256",
    0x009D: "TLS_RSA_WITH_AES_256_GCM_SHA384",
    0x009E: "TLS_DHE_RSA_WITH_AES_128_GCM_SHA256",
    0x009F: "TLS_DHE_RSA_WITH_AES_256_GCM_SHA384",
}
# RFC 8446 4.1.3: a ServerHello with this random is a HelloRetryRequest
HRR_RANDOM = bytes.fromhex(
    "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c")


def name(table, value):
    """Return 'name (0xNNNN)' for a code point."""
    return f"{table.get(value, 'unknown')} (0x{value:04x})"


def read_pcap(path):
    """Yield (src, dst, seq, payload) for every TCP segment with data."""
    with open(path, "rb") as fh:
        data = fh.read()
    magic = data[:4]
    endian = "<" if magic in (b"\xd4\xc3\xb2\xa1", b"\x4d\x3c\xb2\xa1") else ">"
    linktype = struct.unpack(endian + "I", data[20:24])[0]
    off = 24
    while off + 16 <= len(data):
        incl = struct.unpack(endian + "I", data[off + 8:off + 12])[0]
        pkt = data[off + 16:off + 16 + incl]
        off += 16 + incl
        if linktype == 1:            # Ethernet
            eth_type, ip_off = struct.unpack("!H", pkt[12:14])[0], 14
        elif linktype == 113:        # Linux cooked (SLL)
            eth_type, ip_off = struct.unpack("!H", pkt[14:16])[0], 16
        elif linktype == 276:        # Linux cooked v2 (SLL2)
            eth_type, ip_off = struct.unpack("!H", pkt[0:2])[0], 20
        else:
            raise SystemExit(f"ERROR: unsupported pcap linktype {linktype}")
        if eth_type != 0x0800 or pkt[ip_off + 9] != 6:
            continue                 # IPv4 / TCP only
        ihl = (pkt[ip_off] & 0x0F) * 4
        total = struct.unpack("!H", pkt[ip_off + 2:ip_off + 4])[0]
        src = ".".join(str(b) for b in pkt[ip_off + 12:ip_off + 16])
        dst = ".".join(str(b) for b in pkt[ip_off + 16:ip_off + 20])
        tcp = ip_off + ihl
        sport, dport, seq = struct.unpack("!HHI", pkt[tcp:tcp + 8])
        doff = (pkt[tcp + 12] >> 4) * 4
        payload = pkt[tcp + doff:ip_off + total]
        if payload:
            yield f"{src}:{sport}", f"{dst}:{dport}", seq, payload


def streams(path):
    """Reassemble the payload per direction, ordered by sequence number."""
    flows = {}
    for src, dst, seq, payload in read_pcap(path):
        flows.setdefault((src, dst), {})[seq] = payload
    for key, segs in flows.items():
        yield key, b"".join(segs[s] for s in sorted(segs))


def extensions(body, pos):
    """Return {type: data} for the extension block starting at pos."""
    exts = {}
    if pos + 2 > len(body):
        return exts
    end = pos + 2 + struct.unpack("!H", body[pos:pos + 2])[0]
    pos += 2
    while pos + 4 <= end:
        etype, elen = struct.unpack("!HH", body[pos:pos + 4])
        exts[etype] = body[pos + 4:pos + 4 + elen]
        pos += 4 + elen
    return exts


def client_hello(body):
    """Describe a ClientHello."""
    pos = 2 + 32
    pos += 1 + body[pos]                                     # session id
    nsuites = struct.unpack("!H", body[pos:pos + 2])[0]
    suites = [struct.unpack("!H", body[pos + 2 + i:pos + 4 + i])[0]
              for i in range(0, nsuites, 2)]
    pos += 2 + nsuites
    pos += 1 + body[pos]                                     # compression
    exts = extensions(body, pos)
    out = [f"  suites offered: {len(suites)}, first {name(SUITES, suites[0])}"]
    if 43 in exts:
        vers = exts[43][1:]
        out.append("  supported_versions: " + ", ".join(
            VERSIONS.get(struct.unpack("!H", vers[i:i + 2])[0], "?")
            for i in range(0, len(vers), 2)))
    if 10 in exts:
        grp = exts[10][2:]
        out.append("  supported_groups: " + ", ".join(
            name(GROUPS, struct.unpack("!H", grp[i:i + 2])[0])
            for i in range(0, len(grp), 2)))
    if 51 in exts:
        ks, i, shares = exts[51][2:], 0, []
        while i + 4 <= len(ks):
            grp, klen = struct.unpack("!HH", ks[i:i + 4])
            shares.append(f"{name(GROUPS, grp)} [{klen} bytes]")
            i += 4 + klen
        out.append("  client share: " + ", ".join(shares))
    return out


def server_hello(body):
    """Describe a ServerHello or HelloRetryRequest."""
    version = struct.unpack("!H", body[0:2])[0]
    hrr = body[2:34] == HRR_RANDOM
    pos = 2 + 32
    pos += 1 + body[pos]
    suite = struct.unpack("!H", body[pos:pos + 2])[0]
    exts = extensions(body, pos + 3)
    if 43 in exts:
        version = struct.unpack("!H", exts[43][:2])[0]
    out = [f"  {'HelloRetryRequest' if hrr else 'ServerHello'}: "
           f"TLS {VERSIONS.get(version, hex(version))}, {name(SUITES, suite)}"]
    if 51 in exts:
        grp = struct.unpack("!H", exts[51][:2])[0]
        out.append(f"  selected group: {name(GROUPS, grp)}")
    return out


def server_key_exchange(body):
    """TLS 1.2 ECDHE: curve_type 3 = named_curve."""
    if body and body[0] == 3:
        grp = struct.unpack("!H", body[1:3])[0]
        return [f"  ServerKeyExchange (TLS 1.2 ECDHE): {name(GROUPS, grp)}"]
    return []


def handshakes(stream):
    """Scan a byte stream for TLS handshake records (also after a plaintext
    Oracle Net prefix, as with ezTLS on TCP) and describe them."""
    out, pos = [], 0
    while pos + 5 <= len(stream):
        if stream[pos] in (0x14, 0x15, 0x16, 0x17) and stream[pos + 1] == 0x03 \
                and stream[pos + 2] in (1, 2, 3, 4):
            rlen = struct.unpack("!H", stream[pos + 3:pos + 5])[0]
            rec = stream[pos + 5:pos + 5 + rlen]
            i = 0
            # only handshake records are cleartext; others are skipped whole
            while stream[pos] == 0x16 and i + 4 <= len(rec):
                htype = rec[i]
                hlen = int.from_bytes(rec[i + 1:i + 4], "big")
                body = rec[i + 4:i + 4 + hlen]
                try:
                    if htype == 1:
                        out += [f" @{pos} ClientHello"] + client_hello(body)
                    elif htype == 2:
                        out += [f" @{pos}"] + server_hello(body)
                    elif htype == 12:
                        out += server_key_exchange(body)
                except (IndexError, struct.error):
                    pass
                i += 4 + hlen
            pos += 5 + rlen
        else:
            pos += 1
    return out


def main(paths):
    """Print the handshakes of every pcap."""
    for path in paths:
        print(f"== {path}")
        for (src, dst), stream in streams(path):
            lines = handshakes(stream)
            if lines:
                print(f" {src} -> {dst}")
                print("\n".join(lines))


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__)
        print("Usage: tls_groups.py capture.pcap [...]")
        sys.exit(0 if len(sys.argv) > 1 else 1)
    main(sys.argv[1:])
