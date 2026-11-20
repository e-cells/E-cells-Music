import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiyin_music/models/music_models.dart';
import 'package:shiyin_music/services/audio_tagger_service.dart';

void main() {
  group('AudioTaggerService Tests', () {
    const tagger = AudioTaggerService();
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('audio_tagger_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('formatLyricLinesToLrc formats lyrics with timestamps and translation', () {
      final lines = [
        const LyricLine(
          time: Duration(seconds: 1, milliseconds: 250),
          text: '今天我 寒夜里看雪飘过',
          translation: 'Today I watch the snow falling in the cold night',
        ),
        const LyricLine(
          time: Duration(minutes: 1, seconds: 5, milliseconds: 80),
          text: '怀着冷却了的心窝漂远方',
        ),
      ];

      final lrc = AudioTaggerService.formatLyricLinesToLrc(lines);
      expect(lrc, contains('[00:01.25]今天我 寒夜里看雪飘过'));
      expect(lrc, contains('[00:01.25]Today I watch the snow falling in the cold night'));
      expect(lrc, contains('[01:05.08]怀着冷却了的心窝漂远方'));
    });

    test('embedMetadataAndCompanionFiles generates .lrc and .jpg companion files', () async {
      final audioFile = File('${tempDir.path}/海阔天空 - BEYOND.mp3');
      // 写入假 MP3 头部数据
      await audioFile.writeAsBytes(Uint8List.fromList([0xFF, 0xFB, 0x90, 0x64, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]));

      const song = Song(
        id: '123',
        title: '海阔天空',
        artist: 'BEYOND',
        albumName: '海阔天空',
        hash: 'abc123456',
      );

      final fakeCover = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]); // JPEG header
      final lyrics = [
        const LyricLine(
          time: Duration(seconds: 3),
          text: '原谅我这一生不羁放纵爱自由',
        ),
      ];

      final success = await tagger.embedMetadataAndCompanionFiles(
        audioPath: audioFile.path,
        song: song,
        coverBytes: fakeCover,
        lyrics: lyrics,
      );

      expect(success, isTrue);

      // 验证伴生文件生成
      final lrcFile = File('${tempDir.path}/海阔天空 - BEYOND.lrc');
      final jpgFile = File('${tempDir.path}/海阔天空 - BEYOND.jpg');

      expect(await lrcFile.exists(), isTrue);
      expect(await jpgFile.exists(), isTrue);

      final lrcText = await lrcFile.readAsString();
      expect(lrcText, contains('[00:03.00]原谅我这一生不羁放纵爱自由'));

      // 验证音频文件本身已被注入 ID3v2 头部
      final updatedBytes = await audioFile.readAsBytes();
      expect(updatedBytes.length, greaterThan(10));
      expect(updatedBytes[0], 0x49); // 'I'
      expect(updatedBytes[1], 0x44); // 'D'
      expect(updatedBytes[2], 0x33); // '3'
      expect(updatedBytes[3], 0x03); // v2.3

      // 验证伴生文件清理
      await AudioTaggerService.deleteCompanionFiles(audioFile.path);
      expect(await lrcFile.exists(), isFalse);
      expect(await jpgFile.exists(), isFalse);
    });

    test('embedMetadataAndCompanionFiles for FLAC preserves streaminfo and injects vorbis/picture', () async {
      final flacFile = File('${tempDir.path}/测试歌曲 - 歌手.flac');
      // 模拟标准 FLAC: "fLaC" (4 bytes) + STREAMINFO (type 0, is_last 1, 34 bytes data) + 假音频帧 (4 bytes)
      final rawFlac = BytesBuilder();
      rawFlac.add(const [0x66, 0x4C, 0x61, 0x43]); // fLaC
      // STREAMINFO header: is_last=1, type=0 -> 0x80; length=34 -> 0x00, 0x00, 0x22
      rawFlac.add(const [0x80, 0x00, 0x00, 0x22]);
      rawFlac.add(List.filled(34, 0xAA)); // 34 字节 streaminfo
      rawFlac.add(const [0x11, 0x22, 0x33, 0x44]); // 音频数据帧
      await flacFile.writeAsBytes(rawFlac.takeBytes());

      const song = Song(
        id: 'flac_1',
        title: '测试FLAC',
        artist: '测试歌手',
        albumName: '测试专辑',
        hash: 'flac_hash',
      );

      final fakeCover = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]); // JPEG

      final success = await tagger.embedMetadataAndCompanionFiles(
        audioPath: flacFile.path,
        song: song,
        coverBytes: fakeCover,
        rawLrcText: '[00:01.00]FLAC歌词测试',
      );

      expect(success, isTrue);

      final updatedBytes = await flacFile.readAsBytes();
      expect(updatedBytes.sublist(0, 4), [0x66, 0x4C, 0x61, 0x43]);

      // 检查 STREAMINFO 块的 is_last 已经被更新为 0 (0x00)
      expect(updatedBytes[4], 0x00);

      // 检查伴生 .lrc 产生
      final lrcFile = File('${tempDir.path}/测试歌曲 - 歌手.lrc');
      expect(await lrcFile.exists(), isTrue);
      expect(await lrcFile.readAsString(), contains('[00:01.00]FLAC歌词测试'));
    });
  });
}
