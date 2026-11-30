// 存档快照的打包/解包与恢复判据。纯逻辑测试，不碰公共目录。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:podenco_music/backup_restore.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('buildSnapshot / parseSnapshot', () {
    test('键值表打包后能原样解回来', () {
      final raw = BackupRestore.buildSnapshot(
        values: {
          'playlists_v1': '{"playlists":[]}',
          'favorites_v1': '[{"kind":"sirenSong"}]',
          'player_state_v1': '{"index":2}',
          'albums_sort_by_name': true,
        },
        savedAt: DateTime.parse('2026-11-30T10:00:00.000Z'),
      );

      final parsed = BackupRestore.parseSnapshot(jsonEncode(raw));

      expect(parsed, isNotNull);
      expect(parsed!['playlists_v1'], '{"playlists":[]}');
      expect(parsed['favorites_v1'], '[{"kind":"sirenSong"}]');
      expect(parsed['albums_sort_by_name'], true);
    });

    test('版本不符的快照不认', () {
      final parsed = BackupRestore.parseSnapshot(
        '{"app":"Podenco Music","version":999,"savedAt":"x","values":{}}',
      );
      expect(parsed, isNull);
    });

    test('坏 JSON 返回 null，不抛异常', () {
      expect(BackupRestore.parseSnapshot('这不是 json'), isNull);
      expect(BackupRestore.parseSnapshot('[]'), isNull);
      expect(BackupRestore.parseSnapshot('{"version":1}'), isNull);
    });
  });

  group('restoreIfNeeded', () {
    test('本地存档还在时不做恢复', () async {
      SharedPreferences.setMockInitialValues({'playlists_v1': '{}'});
      // isSupported 在非 Android 平台为 false，直接返回 false；
      // 这里只验证「不抛异常、不误恢复」这一层。
      final restored = await BackupRestore.restoreIfNeeded();
      expect(restored, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('playlists_v1'), '{}');
    });
  });
}
