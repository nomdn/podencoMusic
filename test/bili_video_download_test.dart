import 'package:flutter_test/flutter_test.dart';
import 'package:podenco_music/bili_api.dart';
import 'package:podenco_music/bili_video_download.dart';

Map<String, Object> _v(int id, String codecs, String url) =>
    {'id': id, 'codecs': codecs, 'baseUrl': url};

Map<String, Object> _a(String codecs, int bandwidth, String url) =>
    {'codecs': codecs, 'bandwidth': bandwidth, 'baseUrl': url};

void main() {
  group('视频轨挑选', () {
    test('同档位 avc 排最前', () {
      final urls = BiliApi.pickVideoStreams([
        _v(80, 'hev1.1.6.L120.90', 'hevc'),
        _v(80, 'av01.0.08M.08', 'av1'),
        _v(80, 'avc1.640032', 'avc'),
      ], 80);
      expect(urls.first, 'avc');
    });

    test('没有 avc 时 hevc 排在 av01 前（原生合流不认 av01）', () {
      final urls = BiliApi.pickVideoStreams([
        _v(120, 'av01.0.12M.08', 'av1'),
        _v(120, 'hev1.2.4.L153.90', 'hevc'),
      ], 120);
      expect(urls, ['hevc', 'av1']);
    });

    test('hvc1 也算 hevc', () {
      final urls = BiliApi.pickVideoStreams([
        _v(120, 'av01.0.12M.08', 'av1'),
        _v(120, 'hvc1.2.4.L153.90', 'hvc'),
      ], 120);
      expect(urls.first, 'hvc');
    });

    test('目标档位没有时退回最高档，仍按编码排序', () {
      final urls = BiliApi.pickVideoStreams([
        _v(64, 'avc1.64001F', 'avc720'),
        _v(80, 'av01.0.08M.08', 'av1080'),
        _v(80, 'hev1.1.6.L120.90', 'hevc1080'),
      ], 120);
      expect(urls.indexOf('hevc1080'), lessThan(urls.indexOf('av1080')));
    });
  });

  group('音轨挑选', () {
    final mixed = {
      'dash': {
        'audio': [
          _a('fLaC', 1500000, 'flac'),
          _a('ec-3', 640000, 'eac3'),
          _a('mp4a.40.2', 132000, 'aac-high'),
          _a('mp4a.40.2', 67000, 'aac-low'),
        ],
      },
    };

    test('视频下载（preferAac）：AAC 优先于码率更高的 flac / ec-3', () {
      final urls = BiliApi.pickAudioUrls(mixed, preferAac: true);
      expect(urls.first, 'aac-high');
    });

    test('播放器 / 音频下载（默认）：仍按码率挑，不被 AAC 优先拖累', () {
      final urls = BiliApi.pickAudioUrls(mixed);
      expect(urls.first, 'flac');
    });

    test('preferAac 但只有非 AAC 时照样给出', () {
      final urls = BiliApi.pickAudioUrls({
        'dash': {
          'audio': [_a('fLaC', 1500000, 'flac')],
        },
      }, preferAac: true);
      expect(urls, ['flac']);
    });
  });

  group('画质文案', () {
    test('和播放器共用一张表', () {
      expect(BiliVideoDownloader.qualityLabelOf(64), '720P');
      expect(BiliVideoDownloader.qualityLabelOf(80), '1080P');
      expect(BiliVideoDownloader.qualityLabelOf(112), '1080P+');
      expect(BiliVideoDownloader.qualityLabelOf(120), '4K');
    });

    test('表里没有的 id 取不超过它的最高已知档', () {
      expect(BiliVideoDownloader.qualityLabelOf(74), '720P');
      expect(BiliVideoDownloader.qualityLabelOf(127), '4K');
      expect(BiliVideoDownloader.qualityLabelOf(6), '360P');
    });
  });
}
