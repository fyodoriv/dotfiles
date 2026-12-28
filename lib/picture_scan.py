"""Walk containers, retaining everything except framed picture payloads."""
import re
import struct
import zlib

LIMIT = 20_000_000


def require(ok):
    if not ok:
        raise ValueError("invalid picture")


def png(data, text):
    pos = 8
    pixels = zlib.decompressobj()
    started = ended = palette = False
    total = 0
    parts = bytearray(data[:8])
    while pos < len(data):
        size, tag = struct.unpack_from(">I4s", data, pos)
        end = pos + 8 + size
        require(end + 4 <= len(data))
        block = data[pos + 8:end]
        if tag in (b"zTXt", b"iTXt"):
            # Never lose decoded text if a later chunk forces a raw scan.
            try:
                key, payload = block.split(b"\0", 1)
                compressed = True
                if tag == b"iTXt":
                    require(payload[:2] in (b"\0\0", b"\1\0"))
                    compressed = bool(payload[0])
                    _, _, payload = payload[2:].split(b"\0", 2)
                else:
                    require(payload[0] == 0)
                    payload = payload[1:]
                if compressed:
                    decoder = zlib.decompressobj()
                    payload = decoder.decompress(payload, LIMIT - len(text) + 1)
                    require(decoder.eof and not decoder.unused_data)
                text.extend(b"\n" + payload)
                require(len(text) <= LIMIT)
            except (IndexError, ValueError, zlib.error) as exc:
                raise RuntimeError("unreadable picture text") from exc
        require(zlib.crc32(data[pos + 4:end]) == struct.unpack_from(">I", data, end)[0])
        require((tag == b"IHDR") == (pos == 8))
        require(re.fullmatch(b"[a-zA-Z]{4}", tag))
        if tag == b"IDAT":
            parts.extend(data[pos:pos + 8] + data[end:end + 4])
        else:
            parts.extend(data[pos:end + 4])
            ended = started
        pos = end + 4
        if tag == b"IHDR":
            width, height, depth, color, method, filt, interlace = struct.unpack(">IIBBBBB", block)
            channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color)
            require(width and height and channels and method == filt == 0 and interlace <= 1)
            require(depth in (1, 2, 4, 8, 16) and (depth >= 8 or color in (0, 3)))
            require(color != 3 or depth <= 8)
            stride = 1 + (width * channels * depth + 7) // 8
        elif tag == b"PLTE":
            require(not started and not palette and color not in (0, 4))
            require(0 < size <= 768 and size % 3 == 0)
            palette = True
        elif tag == b"IDAT":
            require(not ended and (color != 3 or palette))
            started = True
            while block:
                raw = pixels.decompress(block, 1 << 20)
                require(not pixels.unused_data and total + len(raw) <= 256 << 20)
                if not interlace:
                    require(all(f <= 4 for f in raw[(-total) % stride::stride]))
                total += len(raw)
                block = pixels.unconsumed_tail
        elif tag == b"IEND":
            require(not size and started and pixels.eof and total)
            require(interlace or total == stride * height)
            return parts + b"\n" + data[pos:]
    raise ValueError("missing PNG end")


MARKER = re.compile(rb"\xff[^\x00\xd0-\xd7]")


def jpeg(data):
    pos = keep = 2
    parts = bytearray(data[:2])
    components = set()
    scan = False
    while pos < len(data):
        require(data[pos] == 255)
        while data[pos] == 255:
            pos += 1
        tag = data[pos]
        pos += 1
        if tag == 0xd9:
            require(scan)
            return parts + data[keep:pos] + b"\n" + data[pos:]
        require(tag not in (0, 1) and not 0xd0 <= tag <= 0xd8)
        size = struct.unpack_from(">H", data, pos)[0]
        require(size >= 2 and pos + size <= len(data))
        block = data[pos + 2:pos + size]
        pos += size
        if tag in (0xc0, 0xc1, 0xc2, 0xc3):
            require(not components and size == 8 + 3 * block[5])
            require(any(block[1:3]) and any(block[3:5]))
            components = set(block[6::3])
            require(len(components) == block[5] > 0)
        if tag == 0xda:
            require(block[0] and size == 6 + 2 * block[0])
            selectors = set(block[1:-3:2])
            require(len(selectors) == block[0] and selectors <= components)
            parts.extend(data[keep:pos])
            marker = MARKER.search(data, pos)
            require(marker and marker.start() > pos)
            keep = pos = marker.start()
            scan = True
    raise ValueError("missing JPEG end")


def gif(data):
    def palette(flags):
        return 3 << ((flags & 7) + 1) if flags & 128 else 0

    pos = 13 + palette(data[10])
    require(any(data[6:8]) and any(data[8:10]))
    parts = bytearray()
    keep = 0
    frame = False
    while pos < len(data):
        tag = data[pos]
        if tag == 0x3b:
            require(frame)
            return parts + data[keep:pos + 1] + b"\n" + data[pos + 1:]
        if tag == 0x2c:
            require(any(data[pos+5:pos+7]) and any(data[pos+7:pos+9]))
            pos += 10 + palette(data[pos + 9])
            require(2 <= data[pos] <= 8 and data[pos + 1])
            pos += 1
            parts.extend(data[keep:pos])
            frame = True
        else:
            require(tag == 0x21)
            pos += 2
        joined = bytearray()
        while data[pos]:
            size = data[pos]
            if tag == 0x21:
                joined.extend(data[pos + 1:pos + 1 + size])
            pos += 1 + size
        if tag == 0x2c:
            keep = pos
        elif joined:
            parts.extend(b"\n" + joined + b"\n")
        pos += 1
    raise ValueError("missing GIF trailer")


def webp(data, nested=False):
    pos = 0
    parts = bytearray()
    frame = False
    while pos < len(data):
        tag, size = struct.unpack_from("<4sI", data, pos)
        end = pos + 8 + size
        require(end + (size & 1) <= len(data))
        parts.extend(data[pos:pos + 8])
        block = data[pos + 8:end]
        pos = end + (size & 1)
        if tag == b"ANMF":
            require(not nested and size > 16)
            parts.extend(block[:16] + webp(block[16:], True))
            frame = True
        elif tag == b"VP8 ":
            require(size > 10 and block[3:6] == b"\x9d\x01\x2a")
            require(any(block[6:8]) and any(block[8:10]))
            parts.extend(block[:10])
            frame = True
        elif tag == b"VP8L":
            require(size > 5 and block[0] == 0x2f and block[4] < 32)
            parts.extend(block[:5])
            frame = True
        else:
            parts.extend(block)
        parts.extend(data[end:pos])
    require(frame)
    return parts


def metadata(data):
    """Return None for a full scan. Never discard recovered PNG text."""
    if len(data) > LIMIT:
        return None
    text = bytearray()
    try:
        if data.startswith(b"\x89PNG\r\n\x1a\n"):
            parts = png(data, text)
        elif data.startswith(b"\xff\xd8\xff"):
            parts = jpeg(data)
        elif data.startswith((b"GIF87a", b"GIF89a")):
            parts = gif(data)
        elif data.startswith(b"RIFF") and data[8:12] == b"WEBP":
            end = 8 + int.from_bytes(data[4:8], "little")
            require(end <= len(data))
            parts = data[:12] + webp(data[12:end]) + b"\n" + data[end:]
        else:
            return None
    except (IndexError, ValueError, struct.error, zlib.error):
        parts = data
    # Keep raw EXIF and a view of text with interleaved NULs.
    return parts + text + b"\n" + parts.replace(b"\0", b"")
