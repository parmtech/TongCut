#!/usr/bin/env python3
"""MediaPipe metrics capture checker (slice G, blueprint 4.5).

Reads a classic pcap (emulator `-tcpdump` file) or pcapng
(macOS `tcpdump` default format) taken while the real Face Landmarker ran
(integration_test/beauty_fps_test.dart) and fails if any DNS
query, TLS SNI or HTTP Host names a Google APIs host — the
metrics endpoint observed unblocked on Linux was
play.googleapis.com:443 (docs/BEAUTY_METRICS_CAPTURE.md).

Narrow on purpose: an emulator/runner generates unrelated
system traffic (connectivity checks, NTP, the CI harness
itself), so only *.googleapis.com hostnames fail the check.
Everything else is summarised for the record. A clean run
proves no metrics DNS/TLS left during that capture window;
it is not a real-device proof and does not re-prove the
Windows block (slice C observed an external connection
there despite the proxy block — disclosed, not hidden).

Slice I parser hardening: DNS over TCP, IPv6 extension
headers, double VLAN tags, IPv4 fragments, and TCP stream
reassembly so a ClientHello/HTTP Host split across segments
cannot hide its SNI/Host. Analytics endpoints
(app-measurement.com, google-analytics.com) fail too.

Android emulator system hosts (slice K2, PR #163 capture:
packets=123, hosts remoteprovisioning.googleapis.com,
connectivitycheck.gstatic.com, www.google.com): the AOSP
emulator's own system services emit the first two regardless
of the app — Remote Key Provisioning (keystore attestation
key provisioning, a system UID service) and the captive-
portal connectivity check. The shipped app cannot emit
them: the release APK declares no INTERNET permission
(asserted from the aapt2 permission dump in the same CI job
before the capture, and re-asserted before the checker
runs). With --allow-android-system-hosts (passed ONLY by
the Android emulator job, never macOS) those two EXACT
hostnames are classified as known system traffic and
reported, not failed. Nothing else is allowlisted: every
other *.googleapis.com host (play.googleapis.com included),
analytics endpoints, and any subdomain of an allowlisted
host still fail. www.google.com is deliberately NOT
allowlisted and google.com is not blanket-allowed: no code
in this tree references it (the slice I guest probe pings
example.com, not google.com), so it is Android system
connectivity-validation fallback traffic; it stays visible
in the host summary for the record and, not being a
googleapis/analytics host, does not fail the metrics check
— exactly as before this change.

Usage:
  beauty_metrics_pcap_check.py CAPTURE.pcap [--allow-empty]
      [--allow-android-system-hosts]
  beauty_metrics_pcap_check.py --selftest
Exit 0 = no forbidden hostname seen; 1 = seen / bad input.
--allow-empty is only for captures whose liveness was
verified externally (macOS: tcpdump started + probe marker
ok; Android: emulator process alive with its -tcpdump
argument + guest probe + BEAUTY_FPS detector marker): a
perfectly blocked app can legitimately produce zero
packets (PR #161 Android AOSP capture: packets=0, no
Google services and no INTERNET permission), and failing
that would punish the block for working. It never weakens
the forbidden-host check: a non-empty capture is scanned
exactly the same with or without the flag, and an
unreadable/truncated-header capture still fails.
"""
import struct
import sys
from collections import Counter

FORBIDDEN_SUFFIXES = (
    ".googleapis.com", "googleapis.com",
    ".app-measurement.com", "app-measurement.com",
    ".google-analytics.com", "google-analytics.com",
)

# Exact Android system-service hostnames (see docstring).
# Exact match only: subdomains are NOT covered.
ANDROID_SYSTEM_HOSTS = frozenset({
    "remoteprovisioning.googleapis.com",
    "connectivitycheck.gstatic.com",
})


def _is_android_system_host(host):
    return host.rstrip(".").lower() in ANDROID_SYSTEM_HOSTS


def _is_forbidden(host, allow_android_system=False):
    host = host.rstrip(".").lower()
    if allow_android_system and host in ANDROID_SYSTEM_HOSTS:
        return False
    return any(host == s or host.endswith(s) for s in FORBIDDEN_SUFFIXES)


def _dns_qnames(payload):
    """QNAMEs from a DNS message (queries and responses)."""
    names = []
    if len(payload) < 12:
        return names
    qdcount = struct.unpack(">H", payload[4:6])[0]
    off = 12
    for _ in range(min(qdcount, 16)):
        labels = []
        jumped = False
        jump_off = None
        while off < len(payload):
            length = payload[off]
            if length == 0:
                off += 1
                break
            if length & 0xC0 == 0xC0:
                if off + 1 >= len(payload):
                    return names
                if not jumped:
                    jump_off = off + 2
                off = ((length & 0x3F) << 8) | payload[off + 1]
                jumped = True
                continue
            off += 1
            if off + length > len(payload):
                return names
            labels.append(
                payload[off:off + length].decode("ascii", "replace"))
            off += length
        if labels:
            names.append(".".join(labels))
        off = jump_off if jumped else off + 4  # qtype+qclass
    return names


def _dns_tcp_qnames(payload):
    """QNAMEs from DNS-over-TCP (2-byte length-prefixed)."""
    names = []
    off = 0
    while off + 2 <= len(payload):
        msg_len = struct.unpack(">H", payload[off:off + 2])[0]
        if msg_len < 12 or off + 2 + msg_len > len(payload):
            break
        names.extend(_dns_qnames(payload[off + 2:off + 2 + msg_len]))
        off += 2 + msg_len
    return names


def _tls_sni(payload):
    """SNI hostnames from a TLS ClientHello record, if present."""
    names = []
    try:
        if len(payload) < 5 or payload[0] != 0x16:  # handshake
            return names
        rec_len = struct.unpack(">H", payload[3:5])[0]
        body = payload[5:5 + rec_len]
        if len(body) < 4 or body[0] != 0x01:  # ClientHello
            return names
        hs_len = int.from_bytes(body[1:4], "big")
        hello = body[4:4 + hs_len]
        off = 2 + 32  # version + random
        off += 1 + hello[off]  # session id
        cipher_len = struct.unpack(">H", hello[off:off + 2])[0]
        off += 2 + cipher_len
        off += 1 + hello[off]  # compression methods
        ext_total = struct.unpack(">H", hello[off:off + 2])[0]
        off += 2
        end = min(len(hello), off + ext_total)
        while off + 4 <= end:
            ext_type, ext_len = struct.unpack(
                ">HH", hello[off:off + 4])
            ext = hello[off + 4:off + 4 + ext_len]
            if ext_type == 0 and len(ext) >= 5:  # server_name
                list_len = struct.unpack(">H", ext[0:2])[0]
                pos = 2
                limit = min(len(ext), 2 + list_len)
                while pos + 3 <= limit:
                    name_type = ext[pos]
                    name_len = struct.unpack(
                        ">H", ext[pos + 1:pos + 3])[0]
                    name = ext[pos + 3:pos + 3 + name_len]
                    if name_type == 0 and name:
                        names.append(name.decode("ascii", "replace"))
                    pos += 3 + name_len
            off += 4 + ext_len
    except (IndexError, struct.error):
        return names
    return names


def _http_host(payload):
    try:
        head = payload[:2048].decode("ascii", "replace")
    except Exception:
        return []
    for line in head.split("\r\n"):
        if line.lower().startswith("host:"):
            return [line[5:].strip().split(":")[0]]
    return []


def _ip_payload(frame, linktype):
    """(protocol, src, dst, payload) for IPv4/IPv6, else None."""
    if linktype == 1:  # Ethernet
        if len(frame) < 14:
            return None
        ethertype = struct.unpack(">H", frame[12:14])[0]
        off = 14
        while ethertype in (0x8100, 0x88A8) and len(frame) >= off + 4:
            ethertype = struct.unpack(">H", frame[off + 2:off + 4])[0]
            off += 4
        if ethertype not in (0x0800, 0x86DD):
            return None
        packet = frame[off:]
    elif linktype == 101:  # raw IP
        packet = frame
    elif linktype == 113:  # Linux cooked v1
        if len(frame) < 16:
            return None
        packet = frame[16:]
    elif linktype == 276:  # Linux cooked v2
        if len(frame) < 20:
            return None
        packet = frame[20:]
    else:
        return None
    if not packet:
        return None
    version = packet[0] >> 4
    if version == 4:
        if len(packet) < 20:
            return None
        ihl = (packet[0] & 0x0F) * 4
        frag_off = struct.unpack(">H", packet[6:8])[0] & 0x1FFF
        if frag_off:
            return None  # non-first fragment: no L4 header
        proto = packet[9]
        src = ".".join(str(b) for b in packet[12:16])
        dst = ".".join(str(b) for b in packet[16:20])
        return proto, src, dst, packet[ihl:]
    if version == 6:
        if len(packet) < 40:
            return None
        proto = packet[6]
        src = packet[8:24].hex()
        dst = packet[24:40].hex()
        off = 40
        # Walk extension headers (hop-by-hop, routing,
        # destination options, AH, fragment).
        while proto in (0, 43, 60, 51, 44):
            if proto == 44:  # fragment header, fixed 8 bytes
                if off + 8 > len(packet):
                    return None
                frag = struct.unpack(">H", packet[off + 2:off + 4])[0]
                if frag >> 3:  # non-first fragment
                    return None
                proto = packet[off]
                off += 8
            elif proto == 51:  # AH: length in 4-byte units - 2
                if off + 2 > len(packet):
                    return None
                nxt, hdr_len = packet[off], (packet[off + 1] + 2) * 4
                proto = nxt
                off += hdr_len
            else:
                if off + 2 > len(packet):
                    return None
                nxt, hdr_len = packet[off], (packet[off + 1] + 1) * 8
                proto = nxt
                off += hdr_len
            if off > len(packet):
                return None
        return proto, src, dst, packet[off:]
    return None


def _process_frame(frame, linktype, hosts, dsts, flows=None):
    parsed = _ip_payload(frame, linktype)
    if parsed is None:
        return
    proto, src, dst, payload = parsed
    if proto == 17 and len(payload) >= 8:  # UDP
        sport, dport = struct.unpack(">HH", payload[:4])
        body = payload[8:]
        if sport == 53 or dport == 53:
            for name in _dns_qnames(body):
                hosts[name.lower()] += 1
        dsts[dst] += 1
    elif proto == 6 and len(payload) >= 20:  # TCP
        sport, dport = struct.unpack(">HH", payload[:4])
        seq = struct.unpack(">I", payload[4:8])[0]
        data_off = (payload[12] >> 4) * 4
        body = payload[data_off:]
        if body:
            names = _tls_sni(body) + _http_host(body)
            if sport == 53 or dport == 53:
                names += _dns_tcp_qnames(body)
            for name in names:
                hosts[name.lower()] += 1
            if flows is not None:
                flows.setdefault((src, dst, sport, dport),
                                 []).append((seq, body))
        dsts[dst] += 1


def _reassembled_hosts(flows, hosts):
    """Parse TLS SNI / HTTP Host / TCP-DNS on reassembled
    streams: a ClientHello split across TCP segments must
    not hide its SNI from the per-packet parse."""
    for (src, dst, sport, dport), segments in flows.items():
        if len(segments) < 2:
            continue
        segments.sort(key=lambda item: item[0])
        stream = bytearray()
        expected = None
        for seq, body in segments:
            if expected is None:
                stream += body
                expected = seq + len(body)
            elif seq <= expected:
                overlap = expected - seq
                if overlap < len(body):
                    stream += body[overlap:]
                    expected += len(body) - overlap
            else:
                break  # gap: only the contiguous head is safe
        names = _tls_sni(bytes(stream)) + _http_host(bytes(stream))
        if sport == 53 or dport == 53:
            names += _dns_tcp_qnames(bytes(stream))
        for name in names:
            hosts[name.lower()] += 1


def _check_pcapng(data, allow_android_system=False):
    """pcapng (macOS tcpdump writes this by default)."""
    hosts = Counter()
    dsts = Counter()
    flows = {}
    packets = 0
    truncated_tail = False
    endian = "<"
    linktypes = []
    off = 0
    while off + 12 <= len(data):
        block_type_raw = data[off:off + 4]
        if block_type_raw == b"\x0a\x0d\x0d\x0a":
            # Section Header: byte-order magic at offset 8
            # decides the section endianness.
            bom = data[off + 8:off + 12]
            if bom == b"\x1a\x2b\x3c\x4d":
                endian = ">"
            elif bom == b"\x4d\x3c\x2b\x1a":
                endian = "<"
            else:
                raise ValueError("pcapng bad byte-order magic")
            linktypes = []
            block_type = 0x0A0D0D0A
        else:
            block_type = struct.unpack(
                endian + "I", block_type_raw)[0]
        total_len = struct.unpack(
            endian + "I", data[off + 4:off + 8])[0]
        if total_len < 12 or off + total_len > len(data):
            truncated_tail = True
            break
        body = data[off + 8:off + total_len - 4]
        if block_type == 0x00000001:  # Interface Description
            if len(body) >= 2:
                linktypes.append(
                    struct.unpack(endian + "H", body[:2])[0])
        elif block_type == 0x00000006:  # Enhanced Packet
            if len(body) >= 20:
                iface, _th, _tl, cap_len, _pkt_len = struct.unpack(
                    endian + "IIIII", body[:20])
                frame = body[20:20 + cap_len]
                linktype = (linktypes[iface]
                            if iface < len(linktypes) else 1)
                packets += 1
                _process_frame(frame, linktype, hosts, dsts, flows)
        elif block_type == 0x00000003:  # Simple Packet
            if len(body) >= 4:
                pkt_len = struct.unpack(endian + "I", body[:4])[0]
                frame = body[4:4 + pkt_len]
                linktype = linktypes[0] if linktypes else 1
                packets += 1
                _process_frame(frame, linktype, hosts, dsts, flows)
        off += total_len
    _reassembled_hosts(flows, hosts)
    forbidden = sorted(
        h for h in hosts if _is_forbidden(h, allow_android_system))
    summary = {
        "packets": packets,
        "allowed_system_hosts": (
            {h: hosts[h] for h in sorted(hosts)
             if _is_android_system_host(h)}
            if allow_android_system else {}),
        "linktype": linktypes[0] if linktypes else None,
        "hosts": dict(hosts.most_common(20)),
        "dst_count": len(dsts),
        "truncated_tail": truncated_tail,
    }
    return forbidden, summary


def check_pcap(data, allow_android_system=False):
    """Returns (forbidden_hosts, summary_dict)."""
    if len(data) < 24:
        raise ValueError("pcap too short")
    magic = data[:4]
    if magic == b"\x0a\x0d\x0d\x0a":
        return _check_pcapng(data, allow_android_system)
    if magic == b"\xd4\xc3\xb2\xa1":
        endian, _ns = "<", False
    elif magic == b"\xa1\xb2\xc3\xd4":
        endian, _ns = ">", False
    elif magic == b"\x4d\x3c\xb2\xa1":
        endian, _ns = "<", True
    elif magic == b"\xa1\xb2\x3c\x4d":
        endian, _ns = ">", True
    else:
        raise ValueError(f"not a classic pcap (magic {magic.hex()})")
    linktype = struct.unpack(endian + "I", data[20:24])[0]
    off = 24
    packets = 0
    hosts = Counter()
    dsts = Counter()
    flows = {}
    truncated_tail = False
    while off + 16 <= len(data):
        _ts, _us, incl, _orig = struct.unpack(
            endian + "IIII", data[off:off + 16])
        off += 16
        if off + incl > len(data):
            # Emulator killed mid-write: tolerate a torn tail,
            # everything before it was still checked.
            truncated_tail = True
            break
        frame = data[off:off + incl]
        off += incl
        packets += 1
        _process_frame(frame, linktype, hosts, dsts, flows)
    _reassembled_hosts(flows, hosts)
    forbidden = sorted(
        h for h in hosts if _is_forbidden(h, allow_android_system))
    summary = {
        "packets": packets,
        "allowed_system_hosts": (
            {h: hosts[h] for h in sorted(hosts)
             if _is_android_system_host(h)}
            if allow_android_system else {}),
        "linktype": linktype,
        "hosts": dict(hosts.most_common(20)),
        "dst_count": len(dsts),
        "truncated_tail": truncated_tail,
    }
    return forbidden, summary


def _synthetic_pcap(qname):
    """One Ethernet/IPv4/UDP DNS query packet for qname."""
    dns = struct.pack(">HHHHHH", 0x1234, 0x0100, 1, 0, 0, 0)
    for label in qname.split("."):
        dns += bytes([len(label)]) + label.encode()
    dns += b"\x00" + struct.pack(">HH", 1, 1)
    udp = struct.pack(">HHHH", 53000, 53, 8 + len(dns), 0) + dns
    ip = struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(udp), 1, 0,
                     64, 17, 0) + bytes([10, 0, 2, 15]) + \
        bytes([10, 0, 2, 3]) + udp
    frame = b"\x00" * 12 + struct.pack(">H", 0x0800) + ip
    header = struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0,
                         65535, 1)
    record = struct.pack("<IIII", 0, 0, len(frame), len(frame))
    return header + record + frame


def _synthetic_pcap_multi(qnames):
    """Classic pcap with one DNS query packet per qname."""
    packets = [_synthetic_pcap(q) for q in qnames]
    return packets[0] + b"".join(pkt[24:] for pkt in packets[1:])


def selftest():
    bad, summary = check_pcap(_synthetic_pcap("play.googleapis.com"))
    assert bad == ["play.googleapis.com"], (bad, summary)
    clean, summary = check_pcap(
        _synthetic_pcap("connectivitycheck.gstatic.com"))
    assert clean == [], (clean, summary)
    assert summary["packets"] == 1
    # Torn tail tolerated, earlier packet still checked.
    torn = (_synthetic_pcap("play.googleapis.com")
            + struct.pack("<IIII", 0, 0, 500, 500) + b"\x00" * 10)
    bad, summary = check_pcap(torn)
    assert bad == ["play.googleapis.com"] and summary["truncated_tail"]
    # pcapng wrapping the same DNS frame (macOS tcpdump format).
    classic = _synthetic_pcap("play.googleapis.com")
    frame = classic[24 + 16:]
    def _block(btype, body):
        pad = (-len(body)) % 4
        total = 12 + len(body) + pad
        return (struct.pack("<II", btype, total) + body
                + b"\x00" * pad + struct.pack("<I", total))
    shb = (b"\x0a\x0d\x0d\x0a"
           + struct.pack("<I", 28)
           + struct.pack("<IHHq", 0x1A2B3C4D, 1, 0, -1)
           + struct.pack("<I", 28))
    idb = _block(0x00000001, struct.pack("<HHI", 1, 0, 65535))
    epb = _block(0x00000006,
                 struct.pack("<IIIII", 0, 0, 0, len(frame),
                             len(frame)) + frame)
    bad_ng, summary_ng = check_pcap(shb + idb + epb)
    assert bad_ng == ["play.googleapis.com"], (bad_ng, summary_ng)
    assert summary_ng["packets"] == 1

    # --- Slice I parser hardening cases -------------------
    def _pcap_of(frames):
        header = struct.pack("<IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0,
                             65535, 1)
        out = header
        for fr in frames:
            out += struct.pack("<IIII", 0, 0, len(fr), len(fr)) + fr
        return out

    def _dns_msg(qname):
        dns = struct.pack(">HHHHHH", 0x1234, 0x0100, 1, 0, 0, 0)
        for label in qname.split("."):
            dns += bytes([len(label)]) + label.encode()
        return dns + b"\x00" + struct.pack(">HH", 1, 1)

    def _tcp_frame(sport, dport, seq, body, ethertype=0x0800,
                   vlan_tags=()):
        tcp = struct.pack(">HHIIHHHH", sport, dport, seq, 0,
                          5 << 12, 65535, 0, 0) + body
        ip = struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(tcp), 1,
                         0, 64, 6, 0) + bytes([10, 0, 2, 15]) + \
            bytes([10, 0, 2, 3]) + tcp
        frame = b"\x00" * 12
        for tag in vlan_tags:
            frame += struct.pack(">HH", tag, 7)
        return frame + struct.pack(">H", ethertype) + ip

    # DNS over TCP (length-prefixed) must not hide the qname.
    msg = _dns_msg("play.googleapis.com")
    bad, _ = check_pcap(_pcap_of([
        _tcp_frame(53000, 53, 100, struct.pack(">H", len(msg)) + msg)]))
    assert bad == ["play.googleapis.com"], bad
    # Analytics endpoint over UDP DNS.
    bad, _ = check_pcap(_synthetic_pcap("app-measurement.com"))
    assert bad == ["app-measurement.com"], bad
    # Double VLAN tag around the DNS frame.
    dns_frame = _synthetic_pcap("play.googleapis.com")[24 + 16:]
    tagged = (dns_frame[:12] + struct.pack(">HHHH", 0x88A8, 7,
                                           0x8100, 9)
              + dns_frame[12:])
    bad, _ = check_pcap(_pcap_of([tagged]))
    assert bad == ["play.googleapis.com"], bad
    # IPv6 with a hop-by-hop extension header before UDP DNS.
    udp = struct.pack(">HHHH", 53000, 53, 8 + len(msg), 0) + msg
    ext = bytes([17, 0]) + b"\x00" * 6  # next=UDP, 8 bytes total
    ip6 = (struct.pack(">IHBB", 0x60000000, len(ext) + len(udp),
                       0, 64)
           + bytes(15) + b"\x01" + bytes(15) + b"\x02"
           + ext + udp)
    frame6 = b"\x00" * 12 + struct.pack(">H", 0x86DD) + ip6
    bad, _ = check_pcap(_pcap_of([frame6]))
    assert bad == ["play.googleapis.com"], bad

    def _client_hello(host):
        name = host.encode()
        sni = struct.pack(">H", len(name) + 3) + b"\x00" + \
            struct.pack(">H", len(name)) + name
        exts = struct.pack(">HH", 0, len(sni)) + sni
        hello = (b"\x03\x03" + bytes(32) + b"\x00"
                 + struct.pack(">H", 2) + b"\x13\x01"
                 + b"\x01\x00"
                 + struct.pack(">H", len(exts)) + exts)
        hs = b"\x01" + len(hello).to_bytes(3, "big") + hello
        return b"\x16\x03\x01" + struct.pack(">H", len(hs)) + hs

    # SNI split across two TCP segments: per-packet parse
    # sees nothing, reassembly must catch it.
    hello = _client_hello("play.googleapis.com")
    cut = len(hello) // 2
    bad, _ = check_pcap(_pcap_of([
        _tcp_frame(53000, 443, 1000, hello[:cut]),
        _tcp_frame(53000, 443, 1000 + cut, hello[cut:]),
    ]))
    assert bad == ["play.googleapis.com"], bad
    # Clean split SNI passes.
    hello = _client_hello("example.com")
    cut = len(hello) // 2
    clean, _ = check_pcap(_pcap_of([
        _tcp_frame(53000, 443, 1000, hello[:cut]),
        _tcp_frame(53000, 443, 1000 + cut, hello[cut:]),
    ]))
    assert clean == [], clean

    # Slice K2 Android system-host allowlist: exact hosts only,
    # only when explicitly allowed (Android emulator job).
    system = _synthetic_pcap_multi([
        "remoteprovisioning.googleapis.com",
        "connectivitycheck.gstatic.com",
        "www.google.com",
    ])
    # Without the flag the googleapis system host still fails
    # (macOS/strict behaviour unchanged).
    bad, summary = check_pcap(system)
    assert bad == ["remoteprovisioning.googleapis.com"], (bad, summary)
    assert summary["allowed_system_hosts"] == {}
    # With the flag the PR #163 capture shape passes, both
    # system hosts are reported, and www.google.com is neither
    # allowlisted nor failed (visible in hosts only).
    clean, summary = check_pcap(system, allow_android_system=True)
    assert clean == [], (clean, summary)
    assert summary["packets"] == 3
    assert summary["allowed_system_hosts"] == {
        "connectivitycheck.gstatic.com": 1,
        "remoteprovisioning.googleapis.com": 1,
    }, summary
    assert "www.google.com" in summary["hosts"]
    assert "www.google.com" not in ANDROID_SYSTEM_HOSTS
    assert not _is_forbidden("www.google.com", True)
    # The allowlist never covers metrics/analytics/app hosts,
    # subdomains of allowlisted hosts, or google.com broadly.
    for host in (
        "play.googleapis.com",
        "firebaseinstallations.googleapis.com",
        "ssl.google-analytics.com",
        "google-analytics.com",
        "app-measurement.com",
        "evil.remoteprovisioning.googleapis.com",
        "remoteprovisioning.googleapis.com.evil.example",
    ):
        bad, _summary = check_pcap(
            _synthetic_pcap(host), allow_android_system=True)
        if host.endswith(".evil.example"):
            # Not a googleapis/analytics hostname at all; the
            # point is it is not classified as a system host.
            assert bad == [] and not _is_android_system_host(host)
        else:
            assert bad == [host], (host, bad)
    # A metrics host hiding among system hosts still fails.
    mixed = _synthetic_pcap_multi([
        "remoteprovisioning.googleapis.com",
        "play.googleapis.com",
    ])
    bad, _summary = check_pcap(mixed, allow_android_system=True)
    assert bad == ["play.googleapis.com"], bad
    print("beauty_metrics_pcap_check selftest PASS "
          "(forbidden DNS/TCP-DNS/analytics detected, clean "
          "passes, torn tail tolerated, pcapng, double VLAN, "
          "IPv6 ext header, split-SNI reassembly, Android "
          "system-host allowlist exact-only)")
    return 0


def main(argv):
    if argv == ["--selftest"]:
        return selftest()
    allow_empty = "--allow-empty" in argv
    allow_android_system = "--allow-android-system-hosts" in argv
    paths = [a for a in argv if not a.startswith("--")]
    unknown = [a for a in argv
               if a.startswith("--")
               and a not in ("--allow-empty",
                             "--allow-android-system-hosts")]
    if len(paths) != 1 or unknown:
        print(__doc__)
        return 2
    with open(paths[0], "rb") as fh:
        data = fh.read()
    try:
        forbidden, summary = check_pcap(
            data, allow_android_system=allow_android_system)
    except ValueError as exc:
        print(f"METRICS_CAPTURE FAIL unreadable capture: {exc}")
        return 1
    print(f"METRICS_CAPTURE packets={summary['packets']} "
          f"linktype={summary['linktype']} "
          f"dsts={summary['dst_count']} "
          f"truncated_tail={summary['truncated_tail']} "
          f"hosts={summary['hosts']} "
          f"allowed_system_hosts={summary['allowed_system_hosts']}")
    if summary["packets"] == 0:
        if allow_empty:
            print("METRICS_CAPTURE PASS empty capture accepted "
                  "(--allow-empty: capture liveness verified "
                  "externally; no packet matched the filter)")
            return 0
        print("METRICS_CAPTURE FAIL empty capture: the capture "
              "did not run, so nothing was proven")
        return 1
    if forbidden:
        print(f"METRICS_CAPTURE FAIL forbidden hostname(s) "
              f"seen during beauty run: {forbidden}")
        return 1
    if summary["allowed_system_hosts"]:
        print("METRICS_CAPTURE PASS no metrics/analytics hostname "
              "during the beauty capture window (exact Android "
              "system hosts above are emulator system services; "
              "release APK has no INTERNET permission)")
    else:
        print("METRICS_CAPTURE PASS no *.googleapis.com DNS/TLS/HTTP "
              "hostname during the beauty capture window")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
