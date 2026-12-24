import 'dart:convert';
import 'dart:io';

import 'package:bad_wolf/data.dart';
import 'package:bad_wolf/music.dart';
import 'package:bad_wolf/music_find.dart';
import 'package:flutter_test/flutter_test.dart' hide Finder;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The whole way of a song: found by the addon, checked with TorBox, added, and saved on the phone. TorBox and the addon
// are stand-ins that answer the way the real ones do.

void main() {
  test('finds, adds and saves songs by itself', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    Store.docs = Directory.systemTemp.createTempSync('flow').path;
    Store.apiKey = 'test';
    Store.p.setString('addons', jsonEncode([
      {'url': 'http://pc.test:7171/t/manifest.json', 'on': true, 'enabled': true, 'manifest': {'id': 'bw', 'name': 'PC', 'version': '2.0.0', 'sources': true, 'music': true}},
    ]));
    Mu.load(again: true);
    final a = 'a' * 40, b = 'b' * 40, w = 'c' * 40;
    final asked = <String>[], added = <String>[];
    var later = 0;
    final song = [0xFF, 0xFB, ...List.filled(5000, 1)];
    http.StreamedResponse res(Object j, [int code = 200]) => http.StreamedResponse(Stream.value(j is List<int> ? j : utf8.encode(j is String ? j : jsonEncode(j))), code);
    Map file(int id, String n) => {'id': id, 'name': n, 'size': 6000000};
    final fake = MockClient.streaming((req, body) async {
      final u = req.url;
      if (u.path.endsWith('music.json')) {
        final t = u.queryParameters['title']!;
        asked.add(t);
        if (t == 'Cut Short') return res('{"sources":[]}\n');
        if (t == 'Nowhere') return res('{"sources":[],"done":true}\n');
        final hash = t == 'Slow One' ? w : a;
        return res('${jsonEncode({
              'sources': [
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:$hash', 'infoHash': hash.toUpperCase(), 'seeders': 9, 'size': 90000000, 'title': 'The Band - An Album [MP3]', 'indexer': 'x', 'files': [], 'fit': 'album', 'format': 'mp3', 'score': 50},
              ]
            })}\n{"sources":[],"done":true}\n');
      }
      if (u.path.contains('checkcached')) {
        final h = u.queryParameters['hash']!.split(',');
        return res({
          'success': true,
          'data': [
            if (h.contains(a)) {'hash': a, 'files': [file(0, 'An Album/01 - First Song.mp3'), file(1, 'An Album/02 - Second Song.mp3')]},
          ]
        });
      }
      if (u.path.endsWith('createtorrent')) {
        final s = await utf8.decodeStream(body);
        added.add(s.contains(a) ? 'a' : 'c');
        if (s.contains(a)) expect(s, contains('add_only_if_cached'));
        return res({'success': true, 'data': {'torrent_id': s.contains(a) ? 7 : 8}});
      }
      if (u.path.endsWith('mylist')) {
        final id = u.queryParameters['id'];
        if (id == '7') return res({'success': true, 'data': {'id': 7, 'name': 'An Album', 'hash': a, 'download_finished': true, 'download_present': true, 'progress': 1, 'files': [file(0, 'An Album/01 - First Song.mp3'), file(1, 'An Album/02 - Second Song.mp3')]}});
        if (id == '8') {
          final ok = ++later > 1;
          return res({'success': true, 'data': {'id': 8, 'name': 'An Album', 'hash': w, 'download_state': ok ? 'cached' : 'downloading', 'download_finished': ok, 'download_present': ok, 'progress': ok ? 1 : 0.4, 'files': [file(3, 'An Album/05 - Slow One.mp3')]}});
        }
        if (u.path.contains('usenet')) return res({'success': true, 'data': []});
        // What was in TorBox before.
        return res({'success': true, 'data': [{'id': 3, 'name': 'Other Band - Old Songs', 'hash': b, 'download_finished': true, 'download_present': true, 'files': [file(4, 'Other Band - Old Songs/03 Owned Already.mp3')]}]});
      }
      if (u.path.endsWith('requestdl')) return http.StreamedResponse(Stream.value(song), 200, contentLength: song.length);
      return res({'success': false}, 404);
    });

    await http.runWithClient(() async {
      expect(Addons.enabled().single.music, isTrue);
      Song s(String t, [String a = 'The Band']) => Song.of(t, a, album: 'An Album', ms: 200000);

      // One that TorBox already has cached: added at once, and the right file picked.
      final one = s('Second Song'), c = await Finder.get(one);
      expect(c!.file, 1);
      expect(c.dl, 7);
      expect(Finder.url(c), contains('requestdl'));
      expect(Mu.step(one).$1, Stage.ready);

      // Another from the same album: nothing is asked or added again.
      final had = asked.length, two = s('First Song');
      expect((await Finder.get(two))!.file, 0);
      expect(added, ['a']);
      expect(asked.length, had);

      // One that's in TorBox already, from before.
      final mine = s('Owned Already', 'Other Band');
      expect((await Finder.get(mine))!.dl, 3);
      expect(added, ['a']);

      // One that nobody has.
      final none = s('Nowhere', 'Nobody');
      expect(await Finder.get(none), isNull);
      expect(Mu.step(none).$1, Stage.missing);

      // The PC stopped halfway: that isn't the same as "not found".
      final cut = s('Cut Short', 'Busy Band');
      await expectLater(Finder.get(cut), throwsA(isA<CutShort>()));
      expect(Mu.step(cut).$1, Stage.none);

      // One that TorBox has to fetch first: it says so, then becomes ready and is saved by itself.
      Keeper.start();
      final slow = s('Slow One', 'Slow Band');
      final p = Mu.create('Trip', [one, slow], keep: true);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(Mu.step(slow).$1, Stage.getting);
      expect(Mu.step(one).$1, Stage.saved);
      expect(File(Mu.path(one)!).lengthSync(), 5002);
      for (var i = 0; i < 40 && Mu.step(slow).$1 != Stage.saved; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(Mu.step(slow).$1, Stage.saved);
      expect(added, ['a', 'c']);

      // Taking a song out of a kept playlist frees its room.
      final f = Mu.path(one)!;
      Mu.drop(p, [one.id]);
      expect(File(f).existsSync(), isFalse);
      Mu.flush();
    }, () => fake);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
