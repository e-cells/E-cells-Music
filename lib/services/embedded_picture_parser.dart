import 'dart:convert';
import 'dart:typed_data';

/// 纯 Dart 轻量级音频内嵌封面提取器。
///
/// 支持从本地音频文件或远程 Range 请求获取的前部二进制切片中，
/// 纯内存极速解析提取 ID3v2 (MP3)、FLAC、M4A (MP4) 内嵌封面图片（JPEG/PNG）。
class EmbeddedPictureParser {
  const EmbeddedPictureParser._();

  /// JPEG 图像起始魔数 (SOI): 0xFF, 0xD8, 0xFF
  static const List<int> _jpegHeader = [0xFF, 0xD8, 0xFF];

  /// PNG 图像起始魔数: 0x89, 0x50, 0x4E, 0x47
  static const List<int> _pngHeader = [0x89, 0x50, 0x4E, 0x47];

  /// 从给定的音频头部字节切片中提取内嵌封面图片字节。
  ///
  /// 若未找到内嵌图片或数据截断损坏，返回 null。
  static Uint8List? extractEmbeddedPicture(Uint8List bytes) {
    if (bytes.length < 16) return null;

    // 1. 尝试 ID3v2 (MP3 / WAV 带 ID3)
    if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      final pic = _parseId3v2(bytes);
      if (pic != null) return pic;
    }

    // 2. 尝试 FLAC ('fLaC')
    if (bytes[0] == 0x66 &&
        bytes[1] == 0x4C &&
        bytes[2] == 0x61 &&
        bytes[3] == 0x43) {
      final pic = _parseFlac(bytes);
      if (pic != null) return pic;
    }

    // 3. 尝试 MP4 / M4A (检查 'ftyp' 或 直接搜索 'covr')
    final picM4a = _parseMp4Covr(bytes);
    if (picM4a != null) return picM4a;

    // 4. 容错扫描：如果数据块中包含 'APIC' 或 'covr' 关键字，直接探测图像起始魔数
    return _scanHeuristic(bytes);
  }

  /// 解析 ID3v2 标签中的 APIC / PIC Frame
  static Uint8List? _parseId3v2(Uint8List bytes) {
    final majorVersion = bytes[3]; // 2 -> ID3v2.2, 3 -> ID3v2.3, 4 -> ID3v2.4
    if (majorVersion < 2 || majorVersion > 4) return null;

    // 标签大小为 4 个 7-bit syncsafe 整数 (第 6-9 字节)
    final tagSize = ((bytes[6] & 0x7F) << 21) |
        ((bytes[7] & 0x7F) << 14) |
        ((bytes[8] & 0x7F) << 7) |
        (bytes[9] & 0x7F);

    final maxOffset = (10 + tagSize).clamp(10, bytes.length);
    var offset = 10;

    // ID3v2.4 / 2.3 支持 Extended Header (bit 6 of flags)
    final hasExtendedHeader = (bytes[5] & 0x40) != 0;
    if (hasExtendedHeader && offset + 4 <= maxOffset) {
      final extSize = majorVersion == 4
          ? (((bytes[offset] & 0x7F) << 21) |
              ((bytes[offset + 1] & 0x7F) << 14) |
              ((bytes[offset + 2] & 0x7F) << 7) |
              (bytes[offset + 3] & 0x7F))
          : ((bytes[offset] << 24) |
              (bytes[offset + 1] << 16) |
              (bytes[offset + 2] << 8) |
              bytes[offset + 3]);
      offset += extSize.clamp(0, maxOffset - offset);
    }

    while (offset < maxOffset) {
      if (majorVersion == 2) {
        // ID3v2.2: 3 字节 ID + 3 字节 Size
        if (offset + 6 > maxOffset) break;
        final id = ascii.decode(bytes.sublist(offset, offset + 3), allowInvalid: true);
        final size = (bytes[offset + 3] << 16) |
            (bytes[offset + 4] << 8) |
            bytes[offset + 5];
        if (size <= 0 || offset + 6 + size > bytes.length) break;

        if (id == 'PIC') {
          return _extractPictureFromFrame(bytes, offset + 6, size);
        }
        offset += 6 + size;
      } else {
        // ID3v2.3 / ID3v2.4: 4 字节 ID + 4 字节 Size + 2 字节 Flags
        if (offset + 10 > maxOffset) break;
        final idBytes = bytes.sublist(offset, offset + 4);
        if (idBytes[0] == 0) break; // 填充 0x00 padding，表示 frame 结束

        final id = ascii.decode(idBytes, allowInvalid: true);
        final int size;
        if (majorVersion == 4) {
          // ID3v2.4 frame size 是 7-bit syncsafe
          size = ((bytes[offset + 4] & 0x7F) << 21) |
              ((bytes[offset + 5] & 0x7F) << 14) |
              ((bytes[offset + 6] & 0x7F) << 7) |
              (bytes[offset + 7] & 0x7F);
        } else {
          // ID3v2.3 frame size 是普通 32-bit big endian
          size = (bytes[offset + 4] << 24) |
              (bytes[offset + 5] << 16) |
              (bytes[offset + 6] << 8) |
              bytes[offset + 7];
        }

        if (size <= 0) break;
        final frameDataStart = offset + 10;
        final frameDataEnd = (frameDataStart + size).clamp(frameDataStart, bytes.length);

        if (id == 'APIC') {
          final pic = _extractPictureFromFrame(
            bytes,
            frameDataStart,
            frameDataEnd - frameDataStart,
          );
          if (pic != null) return pic;
        }

        offset = frameDataStart + size;
      }
    }

    return null;
  }

  /// 从 APIC / PIC Frame 内部提取真实图片二进制
  static Uint8List? _extractPictureFromFrame(
    Uint8List bytes,
    int offset,
    int length,
  ) {
    if (length < 8) return null;
    final end = (offset + length).clamp(offset, bytes.length);

    // 优先通过 JPEG / PNG 魔数定位图片起始位置
    for (var i = offset; i < end - 4; i++) {
      if (bytes[i] == _jpegHeader[0] &&
          bytes[i + 1] == _jpegHeader[1] &&
          bytes[i + 2] == _jpegHeader[2]) {
        return Uint8List.sublistView(bytes, i, end);
      }
      if (bytes[i] == _pngHeader[0] &&
          bytes[i + 1] == _pngHeader[1] &&
          bytes[i + 2] == _pngHeader[2] &&
          bytes[i + 3] == _pngHeader[3]) {
        return Uint8List.sublistView(bytes, i, end);
      }
    }

    return null;
  }

  /// 解析 FLAC 中的 METADATA_BLOCK_PICTURE (BlockType == 6)
  static Uint8List? _parseFlac(Uint8List bytes) {
    var offset = 4; // 跳过 'fLaC'

    while (offset + 4 <= bytes.length) {
      final headerByte = bytes[offset];
      final isLast = (headerByte & 0x80) != 0;
      final blockType = headerByte & 0x7F;
      final blockLength = (bytes[offset + 1] << 16) |
          (bytes[offset + 2] << 8) |
          bytes[offset + 3];

      offset += 4;
      if (blockLength <= 0) {
        if (isLast) break;
        continue;
      }

      final blockEnd = (offset + blockLength).clamp(offset, bytes.length);

      if (blockType == 6) {
        // BlockType 6 = PICTURE
        // FLAC Picture Block 结构：
        // 4 bytes: picture type
        // 4 bytes: mime length (L)
        // L bytes: mime string
        // 4 bytes: desc length (D)
        // D bytes: desc string
        // 16 bytes: width(4), height(4), color depth(4), colors used(4)
        // 4 bytes: data length (N)
        // N bytes: picture data
        if (offset + 32 <= blockEnd) {
          var cursor = offset + 4; // 跳过 picture type
          final mimeLength = (bytes[cursor] << 24) |
              (bytes[cursor + 1] << 16) |
              (bytes[cursor + 2] << 8) |
              bytes[cursor + 3];
          cursor += 4 + mimeLength;

          if (cursor + 4 <= blockEnd) {
            final descLength = (bytes[cursor] << 24) |
                (bytes[cursor + 1] << 16) |
                (bytes[cursor + 2] << 8) |
                bytes[cursor + 3];
            cursor += 4 + descLength + 16; // 跳过 desc 与 16 字节尺寸色深

            if (cursor + 4 <= blockEnd) {
              final dataLength = (bytes[cursor] << 24) |
                  (bytes[cursor + 1] << 16) |
                  (bytes[cursor + 2] << 8) |
                  bytes[cursor + 3];
              cursor += 4;

              final picEnd = (cursor + dataLength).clamp(cursor, blockEnd);
              if (picEnd > cursor) {
                return Uint8List.sublistView(bytes, cursor, picEnd);
              }
            }
          }
        }

        // 容错：在 block 内探测 JPEG/PNG 魔数
        for (var i = offset; i < blockEnd - 4; i++) {
          if (bytes[i] == _jpegHeader[0] &&
              bytes[i + 1] == _jpegHeader[1] &&
              bytes[i + 2] == _jpegHeader[2]) {
            return Uint8List.sublistView(bytes, i, blockEnd);
          }
          if (bytes[i] == _pngHeader[0] &&
              bytes[i + 1] == _pngHeader[1] &&
              bytes[i + 2] == _pngHeader[2] &&
              bytes[i + 3] == _pngHeader[3]) {
            return Uint8List.sublistView(bytes, i, blockEnd);
          }
        }
      }

      if (isLast) break;
      offset = blockEnd;
    }

    return null;
  }

  /// 解析 MP4 / M4A 中的 'covr' Atom
  static Uint8List? _parseMp4Covr(Uint8List bytes) {
    final covrIndex = _indexOfAscii(bytes, 'covr');
    if (covrIndex == -1) return null;

    final dataIndex = _indexOfAscii(bytes, 'data', start: covrIndex);
    if (dataIndex == -1 || dataIndex > covrIndex + 64) return null;

    // 'data' atom: 4 字节 size (dataIndex - 4) + 4 字节 'data' + 4 字节 type + 4 字节 flags/locale
    // 图片二进制起始于 dataIndex + 4 + 8 = dataIndex + 12
    final picStart = dataIndex + 12;
    if (picStart < bytes.length) {
      // 验证 JPEG / PNG 魔数
      if (picStart + 3 <= bytes.length &&
          bytes[picStart] == _jpegHeader[0] &&
          bytes[picStart + 1] == _jpegHeader[1] &&
          bytes[picStart + 2] == _jpegHeader[2]) {
        return Uint8List.sublistView(bytes, picStart);
      }
      if (picStart + 4 <= bytes.length &&
          bytes[picStart] == _pngHeader[0] &&
          bytes[picStart + 1] == _pngHeader[1] &&
          bytes[picStart + 2] == _pngHeader[2] &&
          bytes[picStart + 3] == _pngHeader[3]) {
        return Uint8List.sublistView(bytes, picStart);
      }
    }

    // 容错在附近搜索魔数
    final searchEnd = (dataIndex + 48).clamp(dataIndex, bytes.length - 4);
    for (var i = dataIndex; i < searchEnd; i++) {
      if (bytes[i] == _jpegHeader[0] &&
          bytes[i + 1] == _jpegHeader[1] &&
          bytes[i + 2] == _jpegHeader[2]) {
        return Uint8List.sublistView(bytes, i);
      }
      if (bytes[i] == _pngHeader[0] &&
          bytes[i + 1] == _pngHeader[1] &&
          bytes[i + 2] == _pngHeader[2] &&
          bytes[i + 3] == _pngHeader[3]) {
        return Uint8List.sublistView(bytes, i);
      }
    }

    return null;
  }

  /// 容错扫描：若出现特定元数据标识符，直接提取紧随其后的图片魔数切片
  static Uint8List? _scanHeuristic(Uint8List bytes) {
    final apicIndex = _indexOfAscii(bytes, 'APIC');
    if (apicIndex != -1) {
      for (var i = apicIndex; i < (apicIndex + 512).clamp(apicIndex, bytes.length - 4); i++) {
        if (bytes[i] == _jpegHeader[0] &&
            bytes[i + 1] == _jpegHeader[1] &&
            bytes[i + 2] == _jpegHeader[2]) {
          return Uint8List.sublistView(bytes, i);
        }
        if (bytes[i] == _pngHeader[0] &&
            bytes[i + 1] == _pngHeader[1] &&
            bytes[i + 2] == _pngHeader[2] &&
            bytes[i + 3] == _pngHeader[3]) {
          return Uint8List.sublistView(bytes, i);
        }
      }
    }
    return null;
  }

  static int _indexOfAscii(Uint8List bytes, String needle, {int start = 0}) {
    final needleBytes = ascii.encode(needle);
    final limit = bytes.length - needleBytes.length;
    for (var i = start; i <= limit; i++) {
      var match = true;
      for (var j = 0; j < needleBytes.length; j++) {
        if (bytes[i + j] != needleBytes[j]) {
          match = false;
          break;
        }
      }
      if (match) return i;
    }
    return -1;
  }
}
