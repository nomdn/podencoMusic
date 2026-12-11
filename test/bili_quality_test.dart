import 'package:flutter_test/flutter_test.dart';
import 'package:podenco_music/bili_api.dart';

/// 清晰度菜单的档位裁剪。
///
/// 背景：匿名 playurl 的 `accept_quality` 会老实列出 4K/1080P+/1080P，
/// 但实际只下发 720P 的合并流。菜单照单全收就会出现「选了 1080P 还是
/// 720P」——用户只会以为切换坏了。
void main() {
  group('未登录时裁剪可选档位', () {
    test('只保留实际下发档及以下，描述跟着一起对齐', () {
      final r = BiliApi.capAccept(
        accept: [112, 80, 64, 32, 16],
        desc: ['1080P+', '1080P', '720P', '480P', '360P'],
        actual: 64,
      );
      expect(r.accept, [64, 32, 16]);
      expect(r.desc, ['720P', '480P', '360P']);
    });

    test('描述比档位少时用内置表补齐，不串位', () {
      final r = BiliApi.capAccept(
        accept: [112, 80, 64],
        desc: const [],
        actual: 64,
      );
      expect(r.accept, [64]);
      expect(r.desc, ['720P']);
    });

    test('本来就都在实际档以内时原样返回', () {
      final r = BiliApi.capAccept(
        accept: [64, 32, 16],
        desc: ['720P', '480P', '360P'],
        actual: 80,
      );
      expect(r.accept, [64, 32, 16]);
      expect(r.desc, ['720P', '480P', '360P']);
    });

    test('实际档位没在列表里时也不留高档位', () {
      final r = BiliApi.capAccept(
        accept: [120, 80],
        desc: ['4K', '1080P'],
        actual: 64,
      );
      expect(r.accept, isEmpty);
      expect(r.desc, isEmpty);
    });
  });
}
