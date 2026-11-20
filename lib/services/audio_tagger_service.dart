import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/music_models.dart';

/// 音频文件元数据标签（ID3 / FLAC Vorbis Comment / Picture）
/// 以及伴生文件（同名 .lrc / 同名 .jpg）处理服务。
///
/// 采用纯 Dart 原生实现，零第三方 C/C++ 依赖，保障在 Android 车机、
/// 移动端与桌面端 100% 跨平台稳定运行。
class AudioTaggerService {
  const AudioTaggerService();

  /// 将歌曲元数据（封面、歌词、标题、艺术家、专辑）内嵌写入音频文件，
  /// 并同步在同级目录下输出标准同名 `.lrc` 与 `.jpg` 伴生文件。
  ///
  /// 返回写入是否成功。无论成功与否均不会破坏原始音频流（异常时保留原文件）。
  Future<bool> embedMetadataAndCompanionFiles({
    required String audioPath,
    required Song song,
    Uint8List? coverBytes,
    List<LyricLine>? lyrics,
    String? rawLrcText,
    bool createCompanionLrc = true,
    bool createCompanionArtwork = true,
  }) async {
    final file = File(audioPath);
    if (!file.existsSync()) return false;

    // 1. 生成并落盘同名伴生歌词文件 (.lrc)
    final lrcContent = rawLrcText?.trim().isNotEmpty == true
        ? rawLrcText!.trim()
        : (lyrics != null && lyrics.isNotEmpty)
            ? formatLyricLinesToLrc(lyrics)
            : '';

    final pathWithoutExt = _stripExtension(audioPath);

    if (createCompanionLrc && lrcContent.isNotEmpty) {
      try {
        final lrcFile = File('$pathWithoutExt.lrc');
        await lrcFile.writeAsString(lrcContent, encoding: utf8);
        debugPrint('[AudioTagger] 成功生成同名外挂歌词: ${lrcFile.path}');
      } catch (e) {
        debugPrint('[AudioTagger] 生成伴生 .lrc 歌词失败: $e');
      }
    }

    // 2. 生成并落盘同名伴生封面文件 (.jpg)
    if (createCompanionArtwork && coverBytes != null && coverBytes.isNotEmpty) {
      try {
        final ext = isPng(coverBytes) ? 'png' : 'jpg';
        final coverFile = File('$pathWithoutExt.$ext');
        await coverFile.writeAsBytes(coverBytes);
        debugPrint('[AudioTagger] 成功生成同名伴生封面: ${coverFile.path}');
      } catch (e) {
        debugPrint('[AudioTagger] 生成伴生封面图片失败: $e');
      }
    }

    // 3. 内嵌音频标签注入（MP3 / FLAC）
    try {
      final ext = file.path.split('.').last.toLowerCase();
      if (ext == 'mp3') {
        return await _embedMp3Metadata(
          file: file,
          title: song.title,
          artist: song.artist,
          album: song.albumName ?? '',
          coverBytes: coverBytes,
          lyricsText: lrcContent,
        );
      } else if (ext == 'flac') {
        return await _embedFlacMetadata(
          file: file,
          title: song.title,
          artist: song.artist,
          album: song.albumName ?? '',
          coverBytes: coverBytes,
          lyricsText: lrcContent,
        );
      }
      return true;
    } catch (e, stack) {
      debugPrint('[AudioTagger] 内嵌音频标签失败 ($audioPath): $e\n$stack');
      return false;
    }
  }

  /// 将 [LyricLine] 列表格式化为符合国际标准的标准时间轴 LRC 文本。
  static String formatLyricLinesToLrc(List<LyricLine> lines) {
    if (lines.isEmpty) return '';
    final sb = StringBuffer();
    for (final line in lines) {
      final totalMs = line.time.inMilliseconds;
      final m = (totalMs ~/ 60000).toString().padLeft(2, '0');
      final s = ((totalMs % 60000) ~/ 1000).toString().padLeft(2, '0');
      final cs = ((totalMs % 1000) ~/ 10).toString().padLeft(2, '0');
      sb.writeln('[$m:$s.$cs]${line.text}');
      if (line.translation != null && line.translation!.trim().isNotEmpty) {
        sb.writeln('[$m:$s.$cs]${line.translation!.trim()}');
      }
    }
    return sb.toString();
  }

  /// 获取音频文件对应的同名伴生文件路径候选（.lrc, .jpg, .png）。
  static List<String> getCompanionFilePaths(String audioPath) {
    final base = _stripExtension(audioPath);
    return [
      '$base.lrc',
      '$base.jpg',
      '$base.png',
      '$base.jpeg',
    ];
  }

  /// 联动清理指定音频文件的同名伴生文件（.lrc, .jpg, .png 等）。
  static Future<void> deleteCompanionFiles(String audioPath) async {
    final candidates = getCompanionFilePaths(audioPath);
    for (final path in candidates) {
      try {
        final f = File(path);
        if (await f.exists()) {
          await f.delete();
          debugPrint('[AudioTagger] 已清理伴生文件: $path');
        }
      } catch (_) {}
    }
  }

  // ===================== MP3 ID3v2.3 注入器 =====================

  Future<bool> _embedMp3Metadata({
    required File file,
    required String title,
    required String artist,
    required String album,
    Uint8List? coverBytes,
    String? lyricsText,
  }) async {
    final bytes = await file.readAsBytes();
    if (bytes.length < 10) return false;

    // 检查原文件开头是否有旧 ID3v2 标签
    var audioOffset = 0;
    if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      // ID3 header 标识
      final oldTagSize = _decodeSynchsafe(bytes, 6);
      audioOffset = 10 + oldTagSize;
      if (audioOffset > bytes.length) {
        audioOffset = bytes.length;
      }
    }

    // 构建所有 ID3v2 帧
    final frames = <int>[];

    // TIT2: 歌曲标题
    if (title.isNotEmpty) {
      frames.addAll(_buildTextFrame('TIT2', title));
    }
    // TPE1: 歌手 / 艺术家
    if (artist.isNotEmpty) {
      frames.addAll(_buildTextFrame('TPE1', artist));
    }
    // TALB: 专辑
    if (album.isNotEmpty) {
      frames.addAll(_buildTextFrame('TALB', album));
    }
    // USLT: 歌词
    if (lyricsText != null && lyricsText.isNotEmpty) {
      frames.addAll(_buildUsltFrame(lyricsText));
    }
    // APIC: 封面艺术
    if (coverBytes != null && coverBytes.isNotEmpty) {
      frames.addAll(_buildApicFrame(coverBytes));
    }

    if (frames.isEmpty) return true;

    // ID3v2.3 Header (10 bytes)
    // 'I', 'D', '3', 0x03, 0x00, 0x00, size[4]
    final header = <int>[
      0x49, 0x44, 0x33, // "ID3"
      0x03, 0x00, // ID3v2.3.0
      0x00, // flags
      ..._encodeSynchsafe(frames.length),
    ];

    // 组合新文件内容：新 ID3v2 Tag + 原始音频帧数据
    final tempPath = '${file.path}.id3temp';
    final tempFile = File(tempPath);
    final raf = await tempFile.open(mode: FileMode.write);
    try {
      await raf.writeFrom(header);
      await raf.writeFrom(frames);
      if (audioOffset < bytes.length) {
        await raf.writeFrom(bytes, audioOffset, bytes.length);
      }
      await raf.close();

      // 原子替换原文件
      await tempFile.rename(file.path);
      debugPrint('[AudioTagger] 成功写入 MP3 ID3v2 标签: ${file.path}');
      return true;
    } catch (e) {
      await raf.close();
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      rethrow;
    }
  }

  /// 构建 ID3v2.3 文本帧 (UTF-16LE with BOM，极致兼容各类车机与第三方播放器)。
  List<int> _buildTextFrame(String frameId, String text) {
    final payload = <int>[
      0x01, // 编码标识: 0x01 表示 UTF-16 with BOM
      ..._encodeUtf16LeWithBom(text),
    ];
    return _wrapFrame(frameId, payload);
  }

  /// 构建 ID3v2.3 USLT 歌词帧。
  List<int> _buildUsltFrame(String lyrics) {
    final payload = <int>[
      0x01, // 编码标识: UTF-16 with BOM
      0x63, 0x68, 0x69, // 语言代码: 'chi' (中文)
      0x00, 0x00, // 空描述 (null descriptor)
      ..._encodeUtf16LeWithBom(lyrics),
    ];
    return _wrapFrame('USLT', payload);
  }

  /// 构建 ID3v2.3 APIC 封面图片帧。
  List<int> _buildApicFrame(Uint8List imageBytes) {
    final mime = isPng(imageBytes) ? 'image/png' : 'image/jpeg';
    final mimeAscii = ascii.encode(mime);

    final payload = <int>[
      0x00, // 文本编码标识: 0x00 (ISO-8859-1 用于 MIME 和描述)
      ...mimeAscii,
      0x00, // MIME 分隔符
      0x03, // Picture type: 0x03 表示 Front Cover (封面)
      0x00, // 空描述符 (Description = "")
      ...imageBytes,
    ];
    return _wrapFrame('APIC', payload);
  }

  /// 封装 ID3v2.3 帧头部（4字节 ID + 4字节普通大端长度 + 2字节 Flags）。
  List<int> _wrapFrame(String frameId, List<int> payload) {
    final idBytes = ascii.encode(frameId);
    final size = payload.length;
    return <int>[
      idBytes[0], idBytes[1], idBytes[2], idBytes[3],
      (size >> 24) & 0xFF,
      (size >> 16) & 0xFF,
      (size >> 8) & 0xFF,
      size & 0xFF,
      0x00, 0x00, // Flags
      ...payload,
    ];
  }

  // ===================== FLAC Vorbis / Picture 注入器 =====================

  Future<bool> _embedFlacMetadata({
    required File file,
    required String title,
    required String artist,
    required String album,
    Uint8List? coverBytes,
    String? lyricsText,
  }) async {
    final bytes = await file.readAsBytes();
    if (bytes.length < 8) return false;

    // 检查 "fLaC" 魔数
    if (bytes[0] != 0x66 ||
        bytes[1] != 0x4C ||
        bytes[2] != 0x61 ||
        bytes[3] != 0x43) {
      return false;
    }

    // 查找 STREAMINFO 块（必须是 Block 0）并定位音频帧起始位置
    var offset = 4;
    Uint8List? streamInfoBlock;

    while (offset + 4 <= bytes.length) {
      final headerByte = bytes[offset];
      final isLast = (headerByte & 0x80) != 0;
      final blockType = headerByte & 0x7F;
      final blockLen =
          (bytes[offset + 1] << 16) | (bytes[offset + 2] << 8) | bytes[offset + 3];

      final blockStart = offset;
      final blockEnd = offset + 4 + blockLen;
      if (blockEnd > bytes.length) break;

      if (blockType == 0 && streamInfoBlock == null) {
        // STREAMINFO block
        streamInfoBlock = bytes.sublist(blockStart + 4, blockEnd);
      }

      offset = blockEnd;
      if (isLast) break;
    }

    if (streamInfoBlock == null) return false;
    final audioDataOffset = offset;

    // 构建 VORBIS_COMMENT Block (Type 4)
    final vorbisData = _buildVorbisCommentData(
      title: title,
      artist: artist,
      album: album,
      lyrics: lyricsText ?? '',
    );

    // 构建 PICTURE Block (Type 6)
    final pictureData = coverBytes != null && coverBytes.isNotEmpty
        ? _buildFlacPictureData(coverBytes)
        : null;

    final tempPath = '${file.path}.flactemp';
    final tempFile = File(tempPath);
    final raf = await tempFile.open(mode: FileMode.write);

    try {
      // 1. 写入魔数 "fLaC"
      await raf.writeFrom(const [0x66, 0x4C, 0x61, 0x43]);

      // 2. 写入 STREAMINFO Block (is_last = 0)
      await _writeFlacBlock(raf, blockType: 0, isLast: false, data: streamInfoBlock);

      // 3. 写入 VORBIS_COMMENT Block (若有 PICTURE 则 is_last = false，否则 true)
      final hasPic = pictureData != null;
      await _writeFlacBlock(
        raf,
        blockType: 4,
        isLast: !hasPic,
        data: vorbisData,
      );

      // 4. 写入 PICTURE Block (如果有，is_last = true)
      if (hasPic) {
        await _writeFlacBlock(
          raf,
          blockType: 6,
          isLast: true,
          data: pictureData,
        );
      }

      // 5. 写入原始音频数据流
      if (audioDataOffset < bytes.length) {
        await raf.writeFrom(bytes, audioDataOffset, bytes.length);
      }

      await raf.close();

      // 原子替换原文件
      await tempFile.rename(file.path);
      debugPrint('[AudioTagger] 成功写入 FLAC 标签与封面: ${file.path}');
      return true;
    } catch (e) {
      await raf.close();
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
      rethrow;
    }
  }

  Future<void> _writeFlacBlock(
    RandomAccessFile raf, {
    required int blockType,
    required bool isLast,
    required List<int> data,
  }) async {
    final header = <int>[
      (isLast ? 0x80 : 0x00) | (blockType & 0x7F),
      (data.length >> 16) & 0xFF,
      (data.length >> 8) & 0xFF,
      data.length & 0xFF,
    ];
    await raf.writeFrom(header);
    await raf.writeFrom(data);
  }

  /// 构建 FLAC Vorbis Comment 数据块内容。
  List<int> _buildVorbisCommentData({
    required String title,
    required String artist,
    required String album,
    required String lyrics,
  }) {
    final buffer = BytesBuilder();

    // 1. Vendor string (Little Endian uint32 + utf8 bytes)
    final vendorBytes = utf8.encode('shiyin_music');
    _writeUint32Le(buffer, vendorBytes.length);
    buffer.add(vendorBytes);

    // 2. Comments count
    final comments = <String>[];
    if (title.isNotEmpty) comments.add('TITLE=$title');
    if (artist.isNotEmpty) comments.add('ARTIST=$artist');
    if (album.isNotEmpty) comments.add('ALBUM=$album');
    if (lyrics.isNotEmpty) {
      comments.add('LYRICS=$lyrics');
      comments.add('UNSYNCEDLYRICS=$lyrics');
    }

    _writeUint32Le(buffer, comments.length);

    // 3. User comments
    for (final comment in comments) {
      final cBytes = utf8.encode(comment);
      _writeUint32Le(buffer, cBytes.length);
      buffer.add(cBytes);
    }

    return buffer.takeBytes();
  }

  /// 构建 FLAC PICTURE 数据块内容。
  List<int> _buildFlacPictureData(Uint8List imageBytes) {
    final buffer = BytesBuilder();
    final mime = isPng(imageBytes) ? 'image/png' : 'image/jpeg';
    final mimeBytes = ascii.encode(mime);

    // Picture type: 3 (Cover Front)
    _writeUint32Be(buffer, 3);
    // MIME string length & string
    _writeUint32Be(buffer, mimeBytes.length);
    buffer.add(mimeBytes);
    // Description length = 0
    _writeUint32Be(buffer, 0);
    // Width, Height, Color Depth, Colors Used
    _writeUint32Be(buffer, 0); // width
    _writeUint32Be(buffer, 0); // height
    _writeUint32Be(buffer, 24); // depth
    _writeUint32Be(buffer, 0); // colors
    // Picture data length & bytes
    _writeUint32Be(buffer, imageBytes.length);
    buffer.add(imageBytes);

    return buffer.takeBytes();
  }

  // ===================== 辅助编解码工具 =====================

  static List<int> _encodeUtf16LeWithBom(String text) {
    final bytes = <int>[0xFF, 0xFE]; // UTF-16LE BOM
    for (final codeUnit in text.codeUnits) {
      bytes.add(codeUnit & 0xFF);
      bytes.add((codeUnit >> 8) & 0xFF);
    }
    return bytes;
  }

  static List<int> _encodeSynchsafe(int value) {
    return [
      (value >> 21) & 0x7F,
      (value >> 14) & 0x7F,
      (value >> 7) & 0x7F,
      value & 0x7F,
    ];
  }

  static int _decodeSynchsafe(List<int> bytes, int offset) {
    return ((bytes[offset] & 0x7F) << 21) |
        ((bytes[offset + 1] & 0x7F) << 14) |
        ((bytes[offset + 2] & 0x7F) << 7) |
        (bytes[offset + 3] & 0x7F);
  }

  static void _writeUint32Le(BytesBuilder buffer, int value) {
    buffer.add([
      value & 0xFF,
      (value >> 8) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 24) & 0xFF,
    ]);
  }

  static void _writeUint32Be(BytesBuilder buffer, int value) {
    buffer.add([
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ]);
  }

  static bool isPng(Uint8List bytes) {
    if (bytes.length < 8) return false;
    return bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  static String _stripExtension(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1) return path;
    return path.substring(0, dot);
  }
}
