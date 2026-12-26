"""Extract metadata only after parsing the whole picture container."""
import re
import zlib


def require(ok):
    if not ok:
        raise ValueError("invalid picture")


def inflate(data):
    decoder = zlib.decompressobj()
    text = decoder.decompress(data, 8 << 20)
    require(decoder.eof and not decoder.unused_data)
    return text


def png(data):
    pos = 8
    pixels = zlib.decompressobj()
    while pos < len(data):
        size = int.from_bytes(data[pos:pos + 4], "big")
        tag = data[pos + 4:pos + 8]
        end = pos + 8 + size
        require(end + 4 <= len(data))
        require(zlib.crc32(data[pos + 4:end]) == int.from_bytes(data[end:end + 4], "big"))
        block = data[pos + 8:end]
        require((tag == b"IHDR") == (pos == 8))
        pos = end + 4
        if tag == b"IHDR":
            require(size == 13 and any(block[:4]) and any(block[4:8]))
        elif tag == b"IEND":
            require(not size and pos == len(data) and pixels.eof)
            return
        elif tag == b"IDAT":
            # Verify the stream in bounded pieces. Never emit pixel bytes.
            for offset in range(0, size, 65536):
                part = block[offset:offset + 65536]
                while part:
                    pixels.decompress(part, 1 << 20)
                    require(not pixels.unused_data)
                    part = pixels.unconsumed_tail
        elif tag == b"zTXt":
            key, payload = block.split(b"\0", 1)
            require(payload[0] == 0)
            yield key
            yield inflate(payload[1:])
        elif tag == b"iTXt":
            key, payload = block.split(b"\0", 1)
            require(payload[:2] in (b"\0\0", b"\1\0"))
            language, translated, text = payload[2:].split(b"\0", 2)
            yield from (key, language, translated, inflate(text) if payload[0] else text)
        elif tag != b"PLTE":
            # Includes tEXt, eXIf and unknown ancillary chunks.
            yield block
    raise ValueError("missing IEND")


def jpeg(data):
    pos = 2
    frame = scan = False
    while pos < len(data):
        require(data[pos] == 255)
        while data[pos] == 255:
            pos += 1
        tag = data[pos]
        pos += 1
        if tag == 0xd9:
            require(frame and scan and pos == len(data))
            return
        size = int.from_bytes(data[pos:pos + 2], "big")
        require(size >= 2 and pos + size <= len(data))
        if 0xe0 <= tag <= 0xef or tag == 0xfe:
            yield data[pos + 2:pos + size]  # APP segments (EXIF, XMP) and comments
        elif tag in (0xc0, 0xc1, 0xc2, 0xc3):
            require(size >= 11)
            frame = True
        pos += size
        if tag == 0xda:
            require(frame and size >= 8)
            # Skip stuffed bytes and restart markers between progressive scans.
            marker = re.search(rb"\xff[^\x00\xd0-\xd7]", data[pos:])
            require(marker and marker.start())
            pos += marker.start()
            scan = True
    raise ValueError("missing EOI")


def gif(data):
    def palette(flags):
        return 3 << ((flags & 7) + 1) if flags & 128 else 0

    pos = 13 + palette(data[10])
    frame = False
    while pos < len(data):
        tag = data[pos]
        if tag == 0x3b:
            require(frame and pos + 1 == len(data))
            return
        if tag == 0x2c:
            pos += 10 + palette(data[pos + 9])
            require(2 <= data[pos] <= 8 and data[pos + 1])
            pos += 1
            frame = True
        else:
            require(tag == 0x21)
            pos += 2
        parts = []
        while data[pos]:
            size = data[pos]
            if tag == 0x21:
                parts.append(data[pos + 1:pos + size + 1])
            pos += size + 1
        pos += 1
        if parts:
            yield b"".join(parts)
            yield from parts
    raise ValueError("missing GIF trailer")


def webp(data, nested=False):
    pos = 0
    frame = False
    while pos < len(data):
        tag = data[pos:pos + 4]
        size = int.from_bytes(data[pos + 4:pos + 8], "little")
        block = data[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)
        require(pos <= len(data))
        if tag == b"ANMF":
            require(not nested)
            yield from webp(block[16:], True)
            frame = True
        elif tag == b"VP8 ":
            require(size > 10 and block[3:6] == b"\x9d\x01\x2a")
            frame = True
        elif tag == b"VP8L":
            require(size > 5 and block[0] == 0x2f)
            frame = True
        elif tag not in (b"ALPH", b"VP8X", b"ANIM"):
            yield block
    require(frame)


def metadata(data):
    """None selects the original full scan. Empty bytes mean a clean picture."""
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        parts = png(data)
    elif data.startswith(b"\xff\xd8\xff"):
        parts = jpeg(data)
    elif data.startswith((b"GIF87a", b"GIF89a")):
        parts = gif(data)
    elif (data.startswith(b"RIFF") and data[8:12] == b"WEBP"
          and int.from_bytes(data[4:8], "little") == len(data) - 8):
        parts = webp(data[12:])
    else:
        return None
    try:
        text = b"\n".join(parts)
        # EXIF fields can contain UTF-16 with interleaved NULs.
        return text + b"\n" + text.replace(b"\0", b"")
    except (IndexError, ValueError, zlib.error):
        return None
