import 'package:flutter_test/flutter_test.dart';
import 'package:podenco_music/download_format.dart';

void main() {
  group('DownloadFormat', () {
    test('扩展名只在具体格式上给出', () {
      expect(DownloadFormat.source.extension, isNull);
      expect(DownloadFormat.mp3.extension, '.mp3');
      expect(DownloadFormat.wav.extension, '.wav');
    });

    test('未知 id 回落成保持原格式', () {
      expect(DownloadFormat.fromId(null), DownloadFormat.source);
      expect(DownloadFormat.fromId('flac'), DownloadFormat.source);
      expect(DownloadFormat.fromId('mp3'), DownloadFormat.mp3);
    });
  });

  group('targetExtensionFor', () {
    test('默认格式不转换', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.wav',
          format: DownloadFormat.source,
        ),
        isNull,
      );
    });

    test('WAV 源要 MP3 时返回 mp3', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.wav',
          format: DownloadFormat.mp3,
        ),
        '.mp3',
      );
    });

    test('MP3 源要 WAV 时返回 wav', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.mp3',
          format: DownloadFormat.wav,
        ),
        '.wav',
      );
    });

    test('源已经是目标格式就不转', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.mp3',
          format: DownloadFormat.mp3,
        ),
        isNull,
      );
      expect(
        targetExtensionFor(
          sourceExtension: '.wav',
          format: DownloadFormat.wav,
        ),
        isNull,
      );
    });

    test('B站音轨不参与转换', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.m4a',
          format: DownloadFormat.mp3,
          isBili: true,
        ),
        isNull,
      );
    });

    test('没有原生转码能力时一律不转', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.wav',
          format: DownloadFormat.mp3,
          transcodeSupported: false,
        ),
        isNull,
      );
    });

    test('不认识的源格式不硬转', () {
      expect(
        targetExtensionFor(
          sourceExtension: '.flac',
          format: DownloadFormat.mp3,
        ),
        isNull,
      );
    });
  });
}
