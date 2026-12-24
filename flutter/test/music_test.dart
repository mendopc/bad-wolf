import 'dart:convert';
import 'dart:io';

import 'package:bad_wolf/data.dart';
import 'package:bad_wolf/main.dart';
import 'package:bad_wolf/music.dart';
import 'package:bad_wolf/music_bits.dart';
import 'package:bad_wolf/music_check.dart';
import 'package:bad_wolf/music_gain.dart';
import 'package:bad_wolf/music_pages.dart';
import 'package:bad_wolf/music_player.dart';
import 'package:bad_wolf/music_web.dart';
import 'package:bad_wolf/ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Song s(String t, String a, {String album = '', int ms = 200000, String id = ''}) => Song.of(t, a, album: album, ms: ms, id: id);

Future<void> prefs() async {
  SharedPreferences.setMockInitialValues({});
  Store.p = await SharedPreferences.getInstance();
  Store.docs = Directory.systemTemp.createTempSync('mu').path;
  Stats.init();
  Mu.load(again: true);
  Tunes.now.value = null;
  inMusic.value = false;
  musicTab.value = 0;
}

Future<void> phone(WidgetTester t, Widget w) async {
  t.view.physicalSize = const Size(375, 667) * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: appTheme(), builder: (c, child) => MediaQuery.withClampedTextScaling(minScaleFactor: 1.25, maxScaleFactor: 1.25, child: child!), home: w));
  for (var i = 0; i < 4; i++) {
    await t.pump(const Duration(milliseconds: 300));
  }
}

Future<void> done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  for (var i = 0; i < 14; i++) {
    await t.pump(const Duration(seconds: 10));
  }
}

void main() {
  setUp(prefs);

  test('names come to one spelling', () {
    expect(mWords('F*CK LOVE 3+: OVER YOU'), ['fuck', 'love', '3', 'over', 'you']);
    expect(mWords(r'LONG.LIVE.A$AP'), ['long', 'live', 'asap']);
    expect(mWords('Beyoncé & JAY-Z'), ['beyonce', 'jay', 'z']);
    expect(plainName('Good Life (feat. T-Pain)'), 'Good Life');
    expect(plainName('Goodbye & Good Riddance (5 Year Anniversary Edition)'), 'Goodbye & Good Riddance');
    expect(plainName('Ocean Avenue (Acoustic)'), 'Ocean Avenue (Acoustic)');
  });

  test('the same recording is known, other versions are not mixed up', () {
    expect(s('Without Me (feat. Juice WRLD)', 'Halsey').same(s('Without Me', 'Halsey')), isTrue);
    expect(s('Lucid Dreams', 'Juice WRLD', ms: 239000).same(s('Lucid Dreams', 'Juice WRLD', ms: 240500)), isTrue);
    expect(s('Ocean Avenue', 'Yellowcard').same(s('Ocean Avenue (Acoustic)', 'Yellowcard')), isFalse);
    expect(s('Landmines (Live)', 'Sum 41').same(s('Landmines', 'Sum 41')), isFalse);
    expect(s('Without Me', 'Halsey').same(s('Without Me', 'Eminem')), isFalse);
  });

  test('picks the right file out of an album', () {
    final want = s('Combat Baby', 'Metric', album: 'Old World Underground, Where Are You Now?');
    expect(fileFit(want, 'Metric - Old World Underground (2003)/05 - Combat Baby.mp3'), greaterThan(0.9));
    expect(fileFit(want, 'Metric - Live/05 Combat Baby (Live).mp3'), 0);
    expect(fileFit(want, 'Metric/01 - IOU.mp3'), 0);
    expect(fileFit(s('MakeDamnSure', 'Taking Back Sunday'), 'Louder Now/02 Make Damn Sure.mp3'), greaterThan(0.6));
    expect(fileFit(s('Bye Bye (feat. Juice WRLD)', 'Marshmello'), '01. Marshmello, Juice WRLD - Bye Bye.flac'), greaterThan(0.9));
    expect(fileFit(s('Stay', 'The Kid LAROI'), 'Stay With Me Until The Morning Light.mp3'), 0);
    expect(fileFit(s('Ocean Avenue (Acoustic)', 'Yellowcard'), 'Ocean Avenue/03 Ocean Avenue.mp3'), 0);
    expect(fileFit(s('Ocean Avenue (Acoustic)', 'Yellowcard'), 'Ocean Avenue Acoustic/03 Ocean Avenue.mp3'), greaterThan(0.8));
    final b = bestFile(want, [(1, 'a/01 IOU.mp3', 5000000), (2, 'a/05 Combat Baby.flac', 25000000), (3, 'a/05 Combat Baby.mp3', 8000000), (4, 'a/cover.jpg', 1)]);
    expect(b!.$1, 3);
    Mu.best = true;
    expect(bestFile(want, [(2, 'a/05 Combat Baby.flac', 25000000), (3, 'a/05 Combat Baby.mp3', 8000000)])!.$1, 2);
    Mu.best = false;
  });

  test('the song you picked, not one that looks like it (the PC has the same list)', () {
    for (final x in jsonDecode(File('test/fixtures/song_files.json').readAsStringSync()) as List) {
      final v = fileFit(s('${x[0]}', '${x[1]}', album: '${x[2]}'), '${x[3]}', release: '${x[4]}');
      expect(v >= 0.45, x[5], reason: '${x[0]} by ${x[1]}: ${x[3]} in ${x[4]} got $v');
    }
  });

  test('what a file says about itself settles whether it is the song', () async {
    List<int> tag(String id, String t) => [...id.codeUnits, 0, 0, 0, t.length + 1, 0, 0, 3, ...utf8.encode(t)];
    Future<SongFacts?> mp3(String title, String by, int secs) {
      final f = [...tag('TIT2', title), ...tag('TPE1', by)];
      // An MPEG frame with the count of frames in it, the way LAME writes it.
      final n = secs * 44100 ~/ 1152;
      final b = [...'ID3'.codeUnits, 3, 0, 0, 0, 0, f.length >> 7, f.length & 127, ...f, 0xff, 0xfb, 0x90, 0, ...List.filled(32, 0), ...'Xing'.codeUnits, 0, 0, 0, 1, n >> 24, n >> 16 & 255, n >> 8 & 255, n & 255, ...List.filled(6000, 0)];
      return SongCheck.read((at, k) async => b.sublist(at, at + k > b.length ? b.length : at + k), b.length);
    }

    final want = s('Without Me', 'Eminem', album: 'The Eminem Show', ms: 290000);
    final right = await mp3('Without Me', 'Eminem', 290);
    expect((right!.title, right.artist, (right.ms / 1000).round()), ('Without Me', 'Eminem', 290));
    expect(SongCheck.judge(want, right, '01 Without Me.mp3'), Verdict.fine);
    expect(SongCheck.judge(want, (await mp3('Without Me', 'Halsey', 201))!, 'x/01 Without Me.mp3'), Verdict.wrong);
    expect(SongCheck.judge(want, (await mp3('Without Me (Karaoke Version)', 'Eminem', 290))!, '01 Without Me.mp3'), Verdict.wrong);
    expect(SongCheck.judge(want, (await mp3('Without Me', 'Ameritz Tribute Band', 289))!, '01 Without Me.mp3'), Verdict.wrong);
    expect(SongCheck.judge(want, (await mp3('Without Me', 'Eminem', 340))!, '01 Without Me.mp3'), Verdict.close);
    expect(SongCheck.judge(want, (await mp3('Track 01', 'Unknown Artist', 290))!, '01 Without Me.mp3'), Verdict.fine);
    expect(SongCheck.judge(want, (await mp3('Square Dance', 'Eminem', 323))!, '01 Without Me.mp3'), Verdict.wrong);
    expect(SongCheck.judge(s('Dammit', 'blink-182', ms: 165000), (await mp3('Dammit', 'Blink 182', 165))!, 'Dammit.mp3'), Verdict.fine);
  });

  test('a band whose name is written another way is still that band', () {
    expect(SongCheck.judge(s('So What', 'P!nk', ms: 215000), const SongFacts(title: 'So What', artist: 'Pink', ms: 215500), 'So What.mp3'), Verdict.fine);
    expect(SongCheck.judge(s('Stronger', 'Kanye West', ms: 311000), const SongFacts(title: 'Stronger', artist: 'Ye', ms: 311800), 'Stronger.mp3'), Verdict.fine);
    expect(SongCheck.judge(s('Stronger', 'Kanye West', ms: 311000), const SongFacts(title: 'Stronger', artist: 'Kelly Clarkson', ms: 221000), 'Stronger.mp3'), Verdict.wrong);
  });

  test('songs you play a lot stay on the phone, and what you heard is counted by month', () {
    final a = s('One', 'A Band'), b = s('Two', 'A Band');
    final p = Mu.create('Mine', [a, b]);
    expect(Mu.smart('Added this month').length, 2);
    for (var i = 0; i < 3; i++) {
      Mu.played(a, 120000);
    }
    expect(Mu.wanted(), {a.id});
    expect(Mu.heard('')[a.id], (3, 360));
    Mu.fav = 0;
    expect(Mu.wanted(), isEmpty);
    Mu.look(b.id, 'x');
    expect(Mu.smart('Not found yet').single.id, b.id);
    Mu.flush();
    Mu.load(again: true);
    expect(Mu.heard('')[a.id], (3, 360));
    Mu.delete(p);
    Problems.add('Music', 'x uri=http://10.0.0.2:7171/abcdefghijklmnopqrstuvwx/nzb/1.nzb');
    Problems.add('Music', 'x uri=http://10.0.0.2:7171/abcdefghijklmnopqrstuvwx/nzb/1.nzb');
    expect(Problems.all().single, allOf(contains('(2 times)'), isNot(contains('abcdefghijkl'))));
  });

  test('playlists: adding, doubles, combining and what stays on the phone', () {
    final a = s('A Song', 'One'), b = s('B Song', 'Two'), a2 = s('A Song (feat. Three)', 'One', id: 'a77'), c = s('C Song', 'Four');
    final p = Mu.create('Drive', [a, b], keep: true), q = Mu.create('Gym', [a2, c]);
    expect(p.songs.length, 2);
    expect(Mu.add(p, [a2]), 0, reason: 'the same song under another number');
    final (l, twice) = Mu.combined([p, q]);
    expect(l.length, 3);
    expect(twice, 1);
    expect(Mu.wanted(), p.songs.toSet());
    Mu.add(p, [c]);
    expect(Mu.wanted().length, 3, reason: 'a kept playlist keeps what is added later');
    expect(Mu.create('Drive', const []).name, 'Drive 2');
    p.songs.add(p.songs.first);
    expect(Mu.doubles(p), [3]);
    Mu.delete(p);
    expect(Mu.wanted(), isEmpty);
    Mu.flush();
    Mu.load(again: true);
    expect(Mu.lists.map((x) => x.name), ['Drive 2', 'Gym']);
    expect(Mu.of(Mu.lists.last).length, 2);
  });

  test('reads playlists from Apple, Spotify and YouTube pages', () {
    String apple(Object j) => '<html><script type="application/json" id="serialized-server-data">${jsonEncode(j)}</script></html>';
    final songs = MusicWeb.readSongs(apple([
      {
        'data': {
          'sections': [
            {
              'items': [
                {
                  'title': 'The Middle',
                  'artistName': 'Jimmy Eat World',
                  'duration': 168000,
                  'contentDescriptor': {'kind': 'song', 'identifiers': {'storeAdamID': '1440'}, 'url': 'https://music.apple.com/us/song/the-middle/1440'},
                  'artwork': {'dictionary': {'url': 'https://is1-ssl.mzstatic.com/image/x/{w}x{h}{c}.{f}'}},
                }
              ]
            }
          ]
        }
      }
    ]));
    expect(songs.single.id, 'a1440');
    expect(songs.single.ms, 168000);
    expect(songs.single.cover(), contains('300x300bb.jpg'));
    final lists = MusicWeb.readLists(apple({
      'items': [
        {'titleLinks': [{'title': 'Emo Essentials'}], 'subtitleLinks': [{'title': 'Apple Music Punk'}], 'contentDescriptor': {'url': 'https://music.apple.com/us/playlist/emo/pl.1'}},
        {'titleLinks': [{'title': 'An Album'}], 'contentDescriptor': {'url': 'https://music.apple.com/us/album/x/1'}},
      ]
    }));
    expect(lists.single.name, 'Emo Essentials');
    expect(lists.single.by, 'Apple Music Punk');
    final (n, sp) = MusicWeb.readSpotify('<script id="__NEXT_DATA__" type="application/json">${jsonEncode({
          'props': {'name': 'All Out 80s', 'trackList': [{'title': 'Hungry Like the Wolf - 2009 Remaster', 'subtitle': 'Duran Duran', 'duration': 220626}]}
        })}</script>');
    expect(n, 'All Out 80s');
    expect(sp.single.title, 'Hungry Like the Wolf');
    final (yn, yt) = MusicWeb.readYouTube('<title>Mix - YouTube</title><script>var ytInitialData = ${jsonEncode({
          'a': [
            {'playlistVideoRenderer': {'title': {'runs': [{'text': 'Paramore: Misery Business [OFFICIAL VIDEO]'}]}, 'shortBylineText': {'runs': [{'text': 'Paramore'}]}, 'lengthSeconds': '211'}},
            {'lockupViewModel': {'metadata': {'lockupMetadataViewModel': {'title': {'content': 'Mariah Carey - All I Want for Christmas Is You (Official Video)'}, 'metadata': {'contentMetadataViewModel': {'metadataRows': [{'metadataParts': [{'text': {'content': 'Mariah Carey'}}]}]}}}}}},
          ]
        })};</script>');
    expect(yn, 'Mix');
    expect(yt.length, 2);
    expect(yt.last.title, 'All I Want for Christmas Is You');
    expect(yt.last.artist, 'Mariah Carey');
  });

  test('covers keep their shape, and search still works when Apple wants a break', () {
    expect(s('x', 'y').cover(), '');
    String c(String u) => Song('', '', '', art: u).cover(600);
    expect(c('https://is1-ssl.mzstatic.com/image/thumb/a/b.png/100x100SC.DN02.jpg?l=en-US'), endsWith('b.png/600x600SC.DN02.jpg?l=en-US'));
    expect(c('https://is1-ssl.mzstatic.com/image/thumb/a/b.png/1200x630SC.DN02-60.jpg?l=en-US'), endsWith('b.png/600x600SC.DN02.jpg?l=en-US'));
    expect(c('https://is1-ssl.mzstatic.com/image/thumb/a/b.jpg/100x100bb.jpg'), endsWith('b.jpg/600x600bb.jpg'));
    final l = MusicWeb.readHits('<script type="application/json" id="serialized-server-data">${jsonEncode([
          {'title': 'Lucid Dreams', 'subtitle': 'Song \u00b7 Juice WRLD', 'contentDescriptor': {'kind': 'song', 'identifiers': {'storeAdamID': '1571797456'}}},
        ])}</script>');
    expect(l.single.artist, 'Juice WRLD');
    expect(l.single.id, 'a1571797456');
  });

  test('how loud a file says it is', () async {
    Future<List<int>> Function(int, int) of(List<int> b) => (at, n) async => b.sublist(at.clamp(0, b.length), (at + n).clamp(0, b.length));
    final flac = [...'fLaC'.codeUnits, ...List.filled(300, 0), ...'REPLAYGAIN_TRACK_GAIN=-8.25 dB'.codeUnits, ...List.filled(300, 7)];
    expect(await Loudness.read(of(flac)), -8.25);
    // An MP3 by LAME: a 10-byte tag, then the frame with "Xing", and the gain -6.4 (name 1, negative).
    final mp3 = List<int>.filled(3000, 0);
    mp3.setAll(0, [0x49, 0x44, 0x33, 3, 0, 0, 0, 0, 0, 0, 0xff, 0xfb]);
    mp3.setAll(46, [...'Xing'.codeUnits, 0, 0, 0, 15]);
    mp3.setAll(46 + 120, 'LAME3.99r'.codeUnits);
    mp3.setAll(46 + 135, [0x20 | 0x02, 64]);
    expect(await Loudness.read(of(mp3)), -6.4);
    expect(await Loudness.read(of(List.filled(5000, 1))), isNull);
    expect(Loudness.level(-9), lessThan(Loudness.level(-3)));
    expect(Loudness.level(5), 1);
  });

  test('another version takes the place of a missing song', () {
    final a = s('Gone', 'One'), b = s('Other', 'Two'), live = s('Gone (Live)', 'One', id: 'a5');
    final p = Mu.create('P', [a, b]);
    Mu.swap(a, live);
    expect(p.songs, ['a5', b.id]);
  });

  void fill() {
    final l = [for (var i = 0; i < 14; i++) s('A Song With Quite a Long Name Number $i', 'An Artist With a Rather Long Name ${i % 4}', album: 'Album $i', id: 'a$i')];
    final p = Mu.create('A Playlist With a Very Long Name Indeed for a Phone', l, keep: true, by: 'Somebody');
    Mu.create('Gym', l.take(5).toList());
    const st = [Stage.looking, Stage.saving, Stage.getting, Stage.queued];
    for (var i = 0; i < 4; i++) {
      Mu.live['a$i'] = (st[i], 0.45);
    }
    Mu.looks['a5'] = ('c', Mu.now);
    Mu.looks['a6'] = ('u', Mu.now);
    Mu.looks['a7'] = ('x', Mu.now);
    Mu.files['a8'] = 'music/a8.mp3';
    Mu.lastList = p.id;
    Tunes.now.value = l[3];
  }

  testWidgets('every music page fits a small phone with large text', (t) async {
    fill();
    inMusic.value = true;
    await phone(t, const Shell());
    expect(find.text('Listen'), findsWidgets);
    for (final i in [1, 2, 0]) {
      musicTab.value = i;
      await t.pump(const Duration(milliseconds: 400));
      expect(t.takeException(), isNull);
    }
    await done(t);
    for (final w in <Widget>[ListPage(Mu.lists.last), const CombinePage(), OrderPage(Mu.lists.last), const MusicSettings(), const MusicStats(), const SmartPage(0), const SmartPage(3), const MusicDownloads(), const CarPage(), const MusicPlayerPage()]) {
      await phone(t, Scaffold(body: w));
      expect(t.takeException(), isNull, reason: '$w');
      await done(t);
    }
  });

  testWidgets('long press on a song and on a playlist, and adding to a new playlist', (t) async {
    fill();
    await phone(t, Scaffold(body: ListPage(Mu.lists.last)));
    final row = find.byType(SongRow).first;
    await t.scrollUntilVisible(find.byType(SongRow), 120, scrollable: find.byType(Scrollable).first);
    await t.ensureVisible(row);
    await t.pump(const Duration(milliseconds: 300));
    await t.longPress(find.descendant(of: row, matching: find.byType(Text)).first);
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('Play next'), findsOneWidget);
    expect(find.text('Remove from this playlist'), findsOneWidget);
    await t.tap(find.text('Remove from this playlist'));
    await t.pump(const Duration(milliseconds: 600));
    expect(Mu.lists.last.songs.length, 13);
    await t.pump(const Duration(milliseconds: 600));
    await t.tap(find.text('Undo'));
    await t.pump(const Duration(milliseconds: 600));
    expect(Mu.lists.last.songs.length, 14);
    await done(t);
    await phone(t, Scaffold(body: ListRow(Mu.lists.first)));
    await t.longPress(find.text('Gym'));
    await t.pump(const Duration(milliseconds: 600));
    await t.scrollUntilVisible(find.text('Rename'), 80, scrollable: find.byType(Scrollable).last);
    await t.scrollUntilVisible(find.text('Delete playlist'), 80, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text('Delete playlist'));
    await t.pump(const Duration(milliseconds: 600));
    expect(Mu.lists.length, 1);
    await done(t);
  });
}
