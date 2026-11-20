import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/services/embedded_picture_parser.dart';

void main() {
  group('EmbeddedPictureParser 音频内嵌封面提取器测试', () {
    test('1. 空字节或过短数据返回 null', () {
      expect(EmbeddedPictureParser.extractEmbeddedPicture(Uint8List(0)), isNull);
      expect(EmbeddedPictureParser.extractEmbeddedPicture(Uint8List(10)), isNull);
    });

    test('2. ID3v2.3 MP3 包含 APIC JPEG 封面提取成功', () {
      final jpegBytes = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]; // 假 JPEG
      final apicFrameData = [
        0x00, // encoding: ISO-8859-1
        ...ascii.encode('image/jpeg'), 0x00, // MIME
        0x03, // Picture type: Cover front
        ...ascii.encode('cover'), 0x00, // description
        ...jpegBytes,
      ];

      final frameSize = apicFrameData.length;
      final frameHeader = [
        ...ascii.encode('APIC'),
        (frameSize >> 24) & 0xFF,
        (frameSize >> 16) & 0xFF,
        (frameSize >> 8) & 0xFF,
        frameSize & 0xFF,
        0x00, 0x00, // flags
      ];

      final totalTagSize = frameHeader.length + frameSize;
      final id3Header = [
        0x49, 0x44, 0x33, // 'ID3'
        0x03, 0x00, // version 2.3
        0x00, // flags
        (totalTagSize >> 21) & 0x7F,
        (totalTagSize >> 14) & 0x7F,
        (totalTagSize >> 7) & 0x7F,
        totalTagSize & 0x7F,
      ];

      final audioBytes = Uint8List.fromList([
        ...id3Header,
        ...frameHeader,
        ...apicFrameData,
        0x00, 0x00, 0x00, // padding
      ]);

      final extracted = EmbeddedPictureParser.extractEmbeddedPicture(audioBytes);
      expect(extracted, isNotNull);
      expect(extracted!.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    });

    test('3. FLAC 包含 METADATA_BLOCK_PICTURE 提取成功', () {
      final pngBytes = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]; // 假 PNG
      final mime = ascii.encode('image/png');
      final desc = ascii.encode('front');

      final picBlockData = [
        0x00, 0x00, 0x00, 0x03, // picture type 3
        0x00, 0x00, 0x00, mime.length,
        ...mime,
        0x00, 0x00, 0x00, desc.length,
        ...desc,
        0x00, 0x00, 0x01, 0xF4, // width 500
        0x00, 0x00, 0x01, 0xF4, // height 500
        0x00, 0x00, 0x00, 0x18, // depth 24
        0x00, 0x00, 0x00, 0x00, // colors 0
        0x00, 0x00, 0x00, pngBytes.length,
        ...pngBytes,
      ];

      final blockLen = picBlockData.length;
      final blockHeader = [
        0x86, // isLast = true (0x80), type = 6 (0x06)
        (blockLen >> 16) & 0xFF,
        (blockLen >> 8) & 0xFF,
        blockLen & 0xFF,
      ];

      final flacBytes = Uint8List.fromList([
        0x66, 0x4C, 0x61, 0x43, // 'fLaC'
        ...blockHeader,
        ...picBlockData,
      ]);

      final extracted = EmbeddedPictureParser.extractEmbeddedPicture(flacBytes);
      expect(extracted, isNotNull);
      expect(extracted!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    });

    test('4. MP4 / M4A 包含 covr 提取成功', () {
      final jpegBytes = [0xFF, 0xD8, 0xFF, 0xE1];
      final m4aBytes = Uint8List.fromList([
        ...ascii.encode('....covr....data'),
        0x00, 0x00, 0x00, 0x00, // flags
        0x00, 0x00, 0x00, 0x00, // locale
        ...jpegBytes,
        0x00, 0x00,
      ]);

      final extracted = EmbeddedPictureParser.extractEmbeddedPicture(m4aBytes);
      expect(extracted, isNotNull);
      expect(extracted!.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    });
  });
}
