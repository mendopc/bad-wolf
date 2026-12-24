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
    final a = 'a' * 40, b = 'b' * 40, w = 'c' * 40, h2 = 'd' * 40;
    final asked = <String>[], added = <String>[], gone = <String>[], handed = <String>[], news = <String>[], pcIds = <String>{};
    var busy = true, pcKey = false, knows = false;
    Map? told;
    final byNumber = <String>{};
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
        if (t == 'Hidden' && u.queryParameters['album'] == 'discography') {
          return res('${jsonEncode({'sources': [{'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:$h2', 'infoHash': h2, 'seeders': 1, 'size': 900000000, 'title': 'Big Band Discography', 'fit': 'disco', 'format': 'mp3', 'score': 10}]})}\n{"sources":[],"done":true}\n');
        }
        if (t == 'Checked') {
          return res('${jsonEncode({'sources': [
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'7' * 40}', 'infoHash': '7' * 40, 'seeders': 80, 'size': 9000000, 'title': 'Askers - Checked', 'fit': 'song', 'format': 'mp3', 'score': 90},
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:$w', 'infoHash': w, 'seeders': 8, 'size': 90000000, 'title': 'Askers - Checked EP', 'fit': 'song', 'format': 'mp3', 'score': 50},
              ]})}\n{"sources":[],"done":true}\n');
        }
        if (t == 'Dead Copy' || t == 'For The PC') {
          return res('${jsonEncode({'sources': [
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'e' * 40}', 'infoHash': 'e' * 40, 'seeders': 40, 'size': 9000000, 'title': 'Ghosts - Dead Copy', 'fit': 'song', 'format': 'mp3', 'score': 90},
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'f' * 40}', 'infoHash': 'f' * 40, 'seeders': 12, 'size': 90000000, 'title': 'Ghosts - Dead Copy EP', 'fit': 'album', 'format': 'mp3', 'score': 50},
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'9' * 40}', 'infoHash': '9' * 40, 'seeders': 1, 'size': 9000000, 'title': 'Ghosts - Dead Copy (one left)', 'fit': 'song', 'format': 'mp3', 'score': 70},
              ]})}\n{"sources":[],"done":true}\n');
        }
        if (t == 'Small Wins') {
          return res('${jsonEncode({'speeds': {'t2': 1.4}, 'sources': [
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'5' * 40}', 'infoHash': '5' * 40, 'seeders': 900, 'size': 2900000000, 'title': 'Pickers Discography', 'fit': 'disco', 'format': 'mp3', 'score': 99},
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'6' * 40}', 'infoHash': '6' * 40, 'seeders': 500, 'size': 1900000000, 'title': 'Pickers - Big [FLAC]', 'fit': 'album', 'format': 'FLAC', 'score': 90},
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:$w', 'infoHash': w, 'seeders': 2, 'size': 90000000, 'title': 'Pickers - Small', 'fit': 'album', 'format': 'mp3', 'score': 5},
              ]})}\n{"sources":[],"done":true}\n');
        }
        if (t == 'Refused' || t == 'Late' || t == 'Impostor' || t == 'Vanished' || t == 'Stale') {
          final k = t == 'Vanished' ? ['a5'] : t == 'Stale' ? ['a6'] : t == 'Refused' ? ['a1', 'a2'] : (t == 'Late' ? ['b1'] : ['a3', 'a4']);
          return res('${jsonEncode({'sources': [
                for (final (i, x) in k.indexed) {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:${'0' * 38}$x', 'infoHash': '${'0' * 38}$x', 'seeders': 30, 'size': 9000000 + i * 60000000, 'title': 'Testers - $t $i', 'fit': 'song', 'format': 'mp3', 'score': 50},
              ]})}\n{"sources":[],"done":true}\n');
        }
        if (t == 'Race') {
          return res('${jsonEncode({'sources': [
                {'kind': 'magnet', 'url': 'magnet:?xt=urn:btih:$w', 'infoHash': w, 'seeders': 9, 'size': 90000000, 'title': 'Racers - Race', 'fit': 'song', 'format': 'mp3', 'score': 60},
                {'kind': 'nzb', 'url': 'http://pc.test:7171/t/nzb/1.nzb', 'infoHash': '', 'size': 90000000, 'title': 'Racers-Race-2009', 'fit': 'song', 'format': 'mp3', 'score': 40},
              ]})}\n{"sources":[],"done":true}\n');
        }
        final hash = t == 'Slow One' || t == 'Hidden' ? w : a;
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
            if (h.contains(h2)) {'hash': h2, 'files': [file(6, 'Big Band Discography/2001 - Early/04 - Hidden.mp3')]},
            if (h.contains(a)) {'hash': a, 'files': [file(0, 'An Album/01 - First Song.mp3'), file(1, 'An Album/02 - Second Song.mp3')]},
          ]
        });
      }
      if (u.path.endsWith('createtorrent')) {
        final s = await utf8.decodeStream(body);
        if (RegExp('${'0' * 38}([ab]\\d)').firstMatch(s)?.group(1) case final String k) {
          added.add(k);
          if (k == 'a1') return res({'success': false, 'detail': 'An error occurred'});
          news.add(k);
          if (k == 'b1') await Future<void>.delayed(const Duration(seconds: 40)); // it starts, but TorBox forgets to say so
          return res({'success': true, 'data': {'torrent_id': 40 + int.parse(k[1])}});
        }
        if (s.contains('e' * 40)) {
          added.add('dead');
          if (busy) {
            busy = false;
            return res({'success': true, 'data': {'queued_id': 55, 'hash': 'e' * 40}});
          }
          return res({'success': true, 'data': {'torrent_id': 20}});
        }
        if (s.contains('f' * 40)) {
          added.add('live');
          return res({'success': true, 'data': {'torrent_id': 21}});
        }
        if (s.contains('5' * 40) || s.contains('6' * 40)) {
          added.add('big');
          return res({'success': true, 'data': {'torrent_id': 30}});
        }
        added.add(s.contains(a) ? 'a' : (s.contains(h2) ? 'd' : 'c'));
        if (s.contains(h2)) return res({'success': true, 'data': {'torrent_id': 9}});
        if (s.contains(a)) expect(s, contains('add_only_if_cached'));
        return res({'success': true, 'data': {'torrent_id': s.contains(a) ? 7 : 8}});
      }
      if (u.path.endsWith('1.nzb')) return res('<nzb/>');
      if (u.path.endsWith('createusenetdownload')) {
        added.add('n');
        return res({'success': true, 'data': {'usenetdownload_id': 5}});
      }
      if (u.path.endsWith('torrentinfo')) {
        final h = u.queryParameters['hash'];
        if (!knows) return res({'success': false, 'detail': 'nope'}, 500);
        return res({'success': true, 'data': {'hash': h, 'seeds': h == '7' * 40 ? 0 : h == w ? 2 : h == '5' * 40 || h == '6' * 40 ? 400 : 12, 'peers': 1}});
      }
      if (u.path.endsWith('music-line.json')) {
        final j = jsonDecode(await utf8.decodeStream(body)) as Map;
        if (j['phone'] is Map) told = j['phone'] as Map;
        for (final x in (j['add'] as List? ?? const [])) {
          handed.add('${x['title']}');
          pcIds.add('${x['id']}');
          if ('${x['title']}'.startsWith('Nameless')) byNumber.add('${x['id']}');
        }
        for (final x in (j['remove'] as List? ?? const [])) {
          pcIds.remove('$x');
        }
        return res({'key': pcKey, 'paused': false, 'songs': {for (final x in pcIds) x: ['ready', 1, 'torrents', 21, if (byNumber.contains(x)) ...['f' * 40, [77, 'Blank/02.mp3', 6000000]]]}});
      }
      if (u.path.endsWith('controltorrent')) {
        final j = jsonDecode(await utf8.decodeStream(body)) as Map;
        gone.add('${j['torrent_id']} ${j['operation']}');
        return res({'success': true, 'data': null});
      }
      if (u.path.endsWith('controlqueued')) {
        gone.add('q${(jsonDecode(await utf8.decodeStream(body)) as Map)['queued_id']}');
        return res({'success': true, 'data': null});
      }
      if (u.path.endsWith('mylist')) {
        if (u.queryParameters['id'] == '404') return res({'success': false, 'detail': 'Database error'}, 500);
        Map test(String k, String id) => {'id': int.parse(id), 'name': 'Testers', 'hash': '${'0' * 38}$k', 'download_state': 'cached', 'download_finished': true, 'download_present': true, 'progress': 1, 'seeds': 3, 'files': [file(1, 'Testers - ${k == 'a2' ? 'Refused' : (k == 'b1' ? 'Late' : k == 'a5' ? 'Vanished' : k == 'a6' ? 'Stale' : 'Impostor')}.mp3')]};
        final dlId = u.queryParameters['id'];
        if (const {'42': 'a2', '41': 'b1', '43': 'a3', '44': 'a4', '45': 'a5', '46': 'a6'}[dlId] case final String k) return res({'success': true, 'data': test(k, dlId!)});
        if (u.queryParameters['id'] == '20') return res({'success': true, 'data': {'id': 20, 'name': 'Dead Copy', 'hash': 'e' * 40, 'download_state': 'checking', 'download_finished': false, 'download_present': false, 'progress': 0, 'seeds': 0, 'peers': 0, 'files': []}});
        if (u.queryParameters['id'] == '21') return res({'success': true, 'data': {'id': 21, 'name': 'Ghosts - Dead Copy', 'hash': 'f' * 40, 'download_state': 'cached', 'download_finished': true, 'download_present': true, 'progress': 1, 'seeds': 5, 'files': [file(8, 'Ghosts - Dead Copy/01 - Dead Copy.mp3'), file(9, 'Ghosts - Dead Copy/02 - For The PC.mp3')]}});
        final id = u.queryParameters['id'];
        if (id == '7') return res({'success': true, 'data': {'id': 7, 'name': 'An Album', 'hash': a, 'download_finished': true, 'download_present': true, 'progress': 1, 'files': [file(0, 'An Album/01 - First Song.mp3'), file(1, 'An Album/02 - Second Song.mp3')]}});
        if (id == '5') return res({'success': true, 'data': {'id': 5, 'name': 'Racers-Race-2009', 'download_state': 'cached', 'download_finished': true, 'download_present': true, 'progress': 1, 'files': [file(2, 'Racers-Race-2009/01-racers-race.mp3')]}});
        if (id == '9') return res({'success': true, 'data': {'id': 9, 'name': 'Big Band Discography', 'hash': h2, 'download_finished': true, 'download_present': true, 'progress': 1, 'files': [file(6, 'Big Band Discography/2001 - Early/04 - Hidden.mp3')]}});
        if (id == '8') {
          final ok = ++later > 1;
          return res({'success': true, 'data': {'id': 8, 'name': 'An Album', 'hash': w, 'download_state': ok ? 'cached' : 'downloading', 'download_finished': ok, 'download_present': ok, 'progress': ok ? 1 : 0.4, 'files': [file(3, 'An Album/05 - Slow One.mp3')]}});
        }
        if (u.path.contains('usenet')) return res({'success': true, 'data': []});
        if (news.contains('b1')) return res({'success': true, 'data': [test('b1', '41')]});
        // What was in TorBox before.
        return res({'success': true, 'data': [{'id': 3, 'name': 'Other Band - Old Songs', 'hash': b, 'download_finished': true, 'download_present': true, 'files': [file(4, 'Other Band - Old Songs/03 Owned Already.mp3')]}]});
      }
      if (u.path.endsWith('requestdl') && u.queryParameters['torrent_id'] == '43') {
        // The name was right, but it's somebody else's song.
        List<int> tag(String id, String t) => [...id.codeUnits, 0, 0, 0, t.length + 1, 0, 0, 3, ...t.codeUnits];
        final f = [...tag('TIT2', 'Impostor'), ...tag('TPE1', 'Some Tribute Band')];
        final b = [...'ID3'.codeUnits, 3, 0, 0, 0, 0, f.length >> 7, f.length & 127, ...f, ...song];
        return http.StreamedResponse(Stream.value(b), 200, contentLength: b.length);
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

      // One whose own album isn't ready, but which is on a collection that is.
      expect((await Finder.get(s('Hidden', 'Big Band')))!.dl, 9);
      expect(added, ['a', 'd']);
      added.remove('d');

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

      // A slow song you tap: two copies race, and the one that's in first is used.
      added.clear();
      later = -99;
      final race = s('Race', 'Racers');
      expect(await Finder.get(race, fast: true, tapped: true), isNull);
      expect(added.toSet(), {'c', 'n'});
      for (var i = 0; i < 20 && Mu.copies[race.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(Mu.copies[race.id]!.kind, 'usenet');
      expect(Finder.waits.containsKey(race.id), isFalse);

      // The loser of the race doesn't keep a spot in TorBox.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(gone, ['8 delete']);

      // TorBox is full: what it queued is taken out again and the same copy waits its turn. Then that copy turns out to
      // have nobody sharing it: it's cancelled, remembered as dead, and the next best copy is used.
      gone.clear();
      added.clear();
      final dead = s('Dead Copy', 'Ghosts');
      expect(await Finder.get(dead), isNull);
      expect(gone, ['q55']);
      expect(Mu.step(dead).$1, Stage.queued);
      for (var i = 0; i < 200 && Mu.copies[dead.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(added, ['dead', 'dead', 'live']);
      expect(gone, ['q55', '20 delete']);
      expect(Mu.copies[dead.id]!.dl, 21);
      expect(Store.p.getStringList('mu_dead')!.single, startsWith('e' * 40));

      // When TorBox can say who's sharing, a copy with nobody is never added at all.
      knows = true;
      added.clear();
      expect(await Finder.get(s('Checked', 'Askers')), isNull);
      expect(added, ['c']);
      expect(Store.p.getStringList('mu_dead')!.any((x) => x.startsWith('7' * 40)), isTrue);

      // A small copy two people share is in long before a big one that hundreds share, and a discography is never first.
      added.clear();
      expect(await Finder.get(s('Small Wins', 'Pickers')), isNull);
      expect(added, ['c']);

      // A copy TorBox won't take: the next one, at once.
      added.clear();
      final no = s('Refused', 'Testers');
      expect(await Finder.get(no), isNull);
      expect(added, ['a1', 'a2']);
      for (var i = 0; i < 30 && Mu.copies[no.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(Mu.copies[no.id]!.dl, 42);

      // The file turns out to be another song: it's thrown out and the next copy is saved, without anyone doing a thing.
      added.clear();
      final fake = s('Impostor', 'Testers');
      final q = Mu.create('Keep', [fake], keep: true);
      for (var i = 0; i < 90 && Mu.step(fake).$1 != Stage.saved; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(added, ['a3', 'a4']);
      expect(Mu.step(fake).$1, Stage.saved);
      expect(Mu.copies[fake.id]!.dl, 44);
      expect(File(Mu.path(fake)!).lengthSync(), song.length);
      Mu.delete(q);

      // A download from an earlier day that TorBox doesn't have any more, and only gives errors about: another copy, by itself.
      added.clear();
      final gone1 = s('Vanished', 'Testers');
      Mu.learn(gone1);
      Mu.setLive(gone1.id, Stage.getting);
      Finder.waits[gone1.id] = [Wait('torrents', 404, Mu.now, ['old'])];
      // One you tap that has been stuck for long is started over at once.
      final stale = s('Stale', 'Testers');
      Mu.learn(stale);
      Finder.waits[stale.id] = [Wait('torrents', 404, Mu.now - 3 * 3600000, ['old'])];
      expect(await Finder.get(stale, fast: true, tapped: true), isNull);
      expect(added, contains('a6'));
      expect(Finder.waits[stale.id]!.single.dl, 46);
      for (var i = 0; i < 80 && Mu.copies[gone1.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(Mu.copies[gone1.id]!.dl, 45);

      // TorBox takes too long to answer but did start it: that one is used, not a second.
      added.clear();
      final late = s('Late', 'Testers');
      expect(await Finder.get(late), isNull);
      expect(added, ['b1']);
      expect(Finder.waits[late.id]!.single.dl, 41);
      news.clear();

      // With a TorBox key on the PC, the waiting is handed over to it.
      pcKey = true;
      Store.p.setString('addons', Store.p.getString('addons')!.replaceAll('"music":true', '"music":true,"fetch":true'));
      final pc = Song.of('For The PC', 'Ghosts Two', album: 'Other', ms: 200000);
      expect(await Finder.toPc([pc]), isTrue);
      expect(handed, ['For The PC']);
      for (var i = 0; i < 30 && Mu.copies[pc.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(Mu.copies[pc.id]!.file, 9);
      for (var i = 0; i < 10 && pcIds.contains(pc.id); i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(pcIds, isNot(contains(pc.id))); // songs that were waiting on the phone may be on their way there now
      expect(Finder.waits, isEmpty);

      // One you tap goes to the PC too. It looked inside "02.mp3", so the phone just takes the file it names.
      final num2 = s('Nameless Two', 'Blankers');
      await Finder.get(num2, fast: true, tapped: true);
      for (var i = 0; i < 20 && Mu.copies[num2.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect((Mu.copies[num2.id]!.file, Mu.copies[num2.id]!.name), (77, 'Blank/02.mp3'));

      // What still waits on the phone, from before the PC took over, is handed to it: nothing gets stuck here.
      final left = s('Nameless Leftover', 'Blankers');
      Mu.learn(left);
      Finder.waits[left.id] = [Wait('torrents', 404, Mu.now - 9000000, ['old'])];
      expect(await Finder.toPc([s('For The PC', 'Someone Else')]), isTrue);
      for (var i = 0; i < 30 && Mu.copies[left.id] == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      expect(Mu.copies[left.id]!.file, 77);
      expect(Finder.waits.containsKey(left.id), isFalse);
      expect(told?['problems'], isA<List>());

      // Taking a song out of a kept playlist frees its room.
      final f = Mu.path(one)!;
      Mu.drop(p, [one.id]);
      expect(File(f).existsSync(), isFalse);
      Mu.flush();
    }, () => fake);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
