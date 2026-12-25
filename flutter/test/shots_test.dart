import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bad_wolf/catalog.dart';
import 'package:bad_wolf/data.dart';
import 'package:bad_wolf/find.dart';
import 'package:bad_wolf/sources.dart';
import 'package:bad_wolf/library.dart';
import 'package:bad_wolf/main.dart';
import 'package:bad_wolf/marks.dart';
import 'package:bad_wolf/pages.dart';
import 'package:bad_wolf/player.dart';
import 'package:bad_wolf/screens.dart';
import 'package:bad_wolf/bookshelf.dart';
import 'package:bad_wolf/readlog.dart';
import 'package:bad_wolf/stats.dart';
import 'package:bad_wolf/storage.dart';
import 'package:bad_wolf/ui.dart';
import 'package:bad_wolf/whole.dart';
import 'package:bad_wolf/music.dart';
import 'package:bad_wolf/music_pages.dart';
import 'package:bad_wolf/music_player.dart';
import 'package:bad_wolf/music_bits.dart';
import 'package:bad_wolf/music_fresh.dart';
import 'package:bad_wolf/reader.dart';
import 'package:flutter/material.dart' hide Step;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Prints pictures of the main pages into the build log, to look at a design before it ships. Made-up books and covers.

final _key = GlobalKey();

Future<void> fonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT'] ?? File(Platform.resolvedExecutable).parent.parent.parent.parent.path}/bin/cache/artifacts/material_fonts';
  Future<ByteData> f(String n) => File('$dir/$n').readAsBytes().then((b) => ByteData.sublistView(b));
  final r = FontLoader('Roboto');
  for (final n in ['Regular', 'Medium', 'Bold', 'Black']) {
    r.addFont(f('Roboto-$n.ttf'));
  }
  await r.load();
  // The books' own lettering, and the bars' titles: any serif the machine has stands in for Georgia.
  final serif = ['LiberationSerif-Bold.ttf', 'LiberationSerif-Regular.ttf'].map((n) => File('/usr/share/fonts/truetype/liberation/$n')).where((x) => x.existsSync()).toList();
  final g = FontLoader('Georgia');
  for (final x in serif.isEmpty ? [File('$dir/Roboto-Bold.ttf')] : serif) {
    g.addFont(x.readAsBytes().then((b) => ByteData.sublistView(b)));
  }
  await g.load();
  for (final n in ['Literata', 'Bitter', 'Merriweather', 'Atkinson', 'OpenDyslexic']) {
    await (FontLoader(n)..addFont(File('assets/fonts/$n-Regular.${n == 'OpenDyslexic' ? 'otf' : 'ttf'}').readAsBytes().then((b) => ByteData.sublistView(b)))).load();
  }
  await (FontLoader('MaterialIcons')..addFont(f('MaterialIcons-Regular.otf'))).load();
}

Future<String> cover(int i) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final h = (i * 47) % 360;
  c.drawRect(const Rect.fromLTWH(0, 0, 200, 300), Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(200, 300), [HSLColor.fromAHSL(1, h.toDouble(), 0.6, 0.45).toColor(), HSLColor.fromAHSL(1, (h + 50) % 360, 0.6, 0.2).toColor()]));
  c.drawCircle(Offset(60.0 + (i * 31) % 90, 120), 46, Paint()..color = const Color(0x55FFFFFF));
  c.drawRect(const Rect.fromLTWH(24, 220, 150, 10), Paint()..color = const Color(0xCCFFFFFF));
  c.drawRect(const Rect.fromLTWH(24, 240, 90, 7), Paint()..color = const Color(0x88FFFFFF));
  final img = await rec.endRecording().toImage(200, 300);
  final b = await img.toByteData(format: ui.ImageByteFormat.png);
  File('${Store.docs}/shot$i.png').writeAsBytesSync(b!.buffer.asUint8List());
  return 'file:shot$i.png';
}

void main() {
  setUpAll(fonts);
  testWidgets('pictures', (t) async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    Store.docs = Directory.systemTemp.createTempSync('shots').path;
    Stats.init();
    t.view.physicalSize = const Size(393 * 2, 852 * 2);
    t.view.devicePixelRatio = 2;
    t.view.padding = FakeViewPadding(top: 59 * 2, bottom: 34 * 2);
    addTearDown(t.view.reset);
    var n = 0;
    Future<String> pic() async => (await t.runAsync(() => cover(n++)))!;
    void series(int id, String s, int k) => Store.setOwnSeries(id, s, k);
    const names = ['Ember Tide', 'The Hollow Crown of Winter', 'A Map of Quiet Stars', 'Saltwater Saints', 'The Last Lamplighter'];
    final listed = <SeriesBook>[];
    for (var i = 0; i < 5; i++) {
      final c = await pic();
      listed.add(SeriesBook(Ebook(900 + i, names[i], 'Mara Quill', c, 'ol:/works/$i'), 2015 + i, false, number: i + 1));
      if (i > 2) continue;
      Store.addEbook(Ebook(i + 1, names[i], 'Mara Quill', c, 'local:b$i.html'));
      series(i + 1, 'The Tidebound Saga', i + 1);
    }
    SeriesLists.save('The Tidebound Saga', listed);
    Store.setProgress(1, 1);
    Store.setProgress(2, 0.42);
    Store.addBook(const Book('addon:x:1', 'The Hollow Crown of Winter', 'Mara Quill'));
    Store.p.setString('acover_addon:x:1', listed[1].book.cover);
    for (var i = 0; i < 3; i++) {
      Store.addBook(Book('addon:y:$i', 'Orbit Station ${['Alpha', 'Beta', 'Gamma'][i]}', 'J. T. Okafor'));
      Store.p.setString('acover_addon:y:$i', await pic());
      Store.setOwnAudioSeries('addon:y:$i', 'Orbit Station', i + 1);
      Store.setChapterCount('addon:y:$i', 20);
    }
    Store.saveAudioProgress('addon:y:0', 12, 754000);
    for (var i = 0; i < 7; i++) {
      Store.addEbook(Ebook(50 + i, ['Paper Lanterns', 'The Cartographer of Small Rooms', 'Nine Winters', 'Gravity and Other Lies', 'Good Dirt', 'Understory', 'raw_file-name.epub'][i], i == 6 ? '' : 'Author Name', i == 6 ? '' : await pic(), i.isEven ? 'local:c$i.html' : 'apple:$i'));
      Store.setSeriesOf(['Paper Lanterns', 'The Cartographer of Small Rooms', 'Nine Winters', 'Gravity and Other Lies', 'Good Dirt', 'Understory', ''][i], 'Author Name', '');
    }
    Store.setProgress(52, 1);

    Future<void> shot(String name, Widget w, {Future<void> Function()? then}) async {
      await t.runAsync(() async {
        await t.pumpWidget(const SizedBox());
        await t.pumpWidget(RepaintBoundary(key: _key, child: MaterialApp(debugShowCheckedModeBanner: false, theme: appTheme(), home: w)));
        for (var i = 0; i < 6; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          await t.pump(const Duration(milliseconds: 300));
        }
        if (then != null) {
          await then();
          for (var i = 0; i < 6; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 150));
            await t.pump(const Duration(milliseconds: 300));
          }
        }
        final img = await (_key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
        final b = base64Encode((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
        for (var i = 0; i < b.length; i += 3000) {
          // ignore: avoid_print
          print('SHOT $name ${i ~/ 3000} ${b.substring(i, i + 3000 > b.length ? b.length : i + 3000)}');
        }
      });
    }

    // The shelf of books read, and a storage page with something in it.
    int day(int d) => DateTime.now().subtract(Duration(days: d)).millisecondsSinceEpoch;
    String dk(int d) => DateTime.now().subtract(Duration(days: d)).toIso8601String().substring(0, 10);
    var k = 0;
    Future<void> read(String t2, String a, String s, double? num, int pages, int ago, String f, {int days = 0, int rating = 0, bool pics = true, String note = ''}) async =>
        Log.add(ReadBook('x${k++}', t2, a, series: s, number: num, pages: pages, format: f, cover: pics ? await pic() : '', own: true, rating: rating, note: note, dates: [day(ago)], days: {for (var i = 0; i < days; i++) dk(ago + days - 1 - i): 1500 + (i * 2711) % 5200}, secs: [for (var i = 0; i < days; i++) 1500 + (i * 2711) % 5200].fold(0, (x, y) => x + y)));
    const long = ['Iron Harbor', "The Tinker's War", 'Gate of Ashes', 'Embers of the Deep', 'A Nemesis in Glass', 'The Quiet Fleet', 'Rising Salt'];
    for (var i = 0; i < 7; i++) {
      await read(long[i], 'R. S. Holloway', 'The Harbor Cycle', i + 1, const [582, 611, 547, 603, 544, 640, 560][i], 220 - i * 24, i < 5 ? 'audio' : 'ebook', days: 9 + i, rating: 4 + i % 2, note: i == 6 ? 'The best one so far. The harbor scenes felt real, and I did not see the ending coming at all.' : '');
    }
    SeriesLists.save('The Harbor Cycle', [for (var i = 0; i < 9; i++) SeriesBook(Ebook(700 + i, i < 7 ? long[i] : 'Untitled $i', 'R. S. Holloway', '', 'ol:/works/h$i'), 2010 + i, false, number: i + 1)]);
    for (var i = 0; i < 5; i++) {
      await read(const ['The Storm Thief', 'Sea of Lanterns', "The Giant's Bargain", 'Maze of Bells', 'The Last Oracle'][i], 'Nell Farrow', 'Lantern Bay', i + 1, const [377, 279, 312, 361, 381][i], 400 - i * 9, 'ebook', days: 5);
    }
    SeriesLists.save('Lantern Bay', [for (var i = 0; i < 5; i++) SeriesBook(Ebook(720 + i, const ['The Storm Thief', 'Sea of Lanterns', "The Giant's Bargain", 'Maze of Bells', 'The Last Oracle'][i], 'Nell Farrow', '', 'ol:/works/l$i'), 2005 + i, false, number: i + 1)]);
    for (final (i, x) in const [('Winter Wheat', 310), ('A Short History of Almost Every Lighthouse', 412), ('Hollow Bones', 198), ('The Cartographer', 0), ('Night Train to Vesper', 890)].indexed) {
      await read(x.$1, 'Assorted Author', '', null, x.$2, 30 + i * 90, i.isEven ? 'paper' : 'ebook', pics: i != 1);
    }
    Stats.goal = 24;
    Store.p.setString('st_days', jsonEncode({for (var d = 0; d < 300; d++) if (d % 7 != 3) dk(d): (d * 977) % 7600}));
    await t.runAsync(() async {
      void put(String rel, int n) => File(Store.path(rel))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List.filled(n, 1));
      for (var i = 50; i < 56; i++) {
        final e = Store.ebooks().firstWhere((x) => x.id == i);
        put('imports/book$i/a.html', 900000 + i * 41000 % 3000000);
        Store.updateEbook(Ebook(e.id, e.title, e.author, e.cover, '${i == 53 ? 'pdf' : 'local'}:imports/book$i/a.html'));
      }
      for (var i = 0; i < 3; i++) {
        put('audio/y$i/001.mp3', 9000000 + i * 3500000);
        Offline.save('addon:y:$i', ['audio/y$i/001.mp3']);
      }
      put('past/a.json', 740000);
      put('covers/a', 1900000);
      put('audio/old/001.mp3', 1400000);
      Offline.save('gone', ['audio/old/001.mp3']);
    });
    Stats.finish('aaddon:y:1');
    await shot('shelf', const BooksReadPage(), then: () async => t.drag(find.byType(Scrollable).first, const Offset(0, -150)));
    await shot('shelf2', const BooksReadPage(), then: () async => t.drag(find.byType(Scrollable).first, const Offset(0, -900)));
    Store.p.setInt('shelf_look', 1);
    Store.p.setInt('shelf_by', 1);
    await shot('shelflight', const BooksReadPage(), then: () async => t.drag(find.byType(Scrollable).first, const Offset(0, -230)));
    Store.p.setInt('shelf_look', 0);
    Store.p.setInt('shelf_by', 0);
    final onShelf = Log.all().where((b) => b.series == 'The Harbor Cycle').toList();
    await shot('openbook', OpenBookPage(onShelf, 6));
    await shot('opening', OpenBookPage(onShelf, 6), then: () async {
      await t.tap(find.byTooltip('The next book'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 330));
      final img = await (_key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
      final b = base64Encode((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      for (var i = 0; i < b.length; i += 3000) {
        // ignore: avoid_print
        print('SHOT halfway ${i ~/ 3000} ${b.substring(i, i + 3000 > b.length ? b.length : i + 3000)}');
      }
    });
    await shot('openbook2', OpenBookPage(onShelf, 6), then: () async => t.tap(find.text('Turn the page')));
    await shot('editread', EditReadPage(book: onShelf[6]));
    await shot('room', const StorageSettings());
    await shot('room2', const StorageSettings(), then: () async {
      await t.tap(find.text('Audiobooks'));
      await t.pump(const Duration(milliseconds: 300));
      t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(560);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Clear cache'));
    });
    await shot('stats1', const StatsScreen());
    await shot('stats2', const StatsScreen(), then: () async => t.drag(find.byType(Scrollable).first, const Offset(0, -900)));
    await shot('year', const YearPage());
    // The music part, with made-up songs in every state.
    Mu.load(again: true);
    const tunes = ['Porch Light Season', 'Exit 41', 'Half a Tank', 'Loud Quiet Loud', 'Static on the Line', 'Paper Crowns', 'Gravel Heart', 'Seventeen Forever Ago', 'Summer Teeth', 'Slow Riot', 'Good Bruise', 'North of Nowhere'];
    const bands = ['The Midnight Lot', 'Cardinal Avenue', 'Juniper Wrecks', 'Neon Parade'];
    final songs = [for (var i = 0; i < 12; i++) Song('a$i', tunes[i], bands[i % 4], album: 'Side ${i % 3}', art: await pic(), ms: 180000 + i * 7000, artistId: '${i % 4}')];
    final drive = Mu.create('Late Night Drive', songs, keep: true);
    Mu.create('Gym', songs.reversed.take(6).toList());
    Mu.create('Emo Essentials', songs.skip(3).take(7).toList(), by: 'Apple Music');
    for (final i in [0, 1, 2]) {
      Mu.files['a$i'] = 'music/a$i.mp3';
    }
    Mu.live['a3'] = (Stage.saving, 0.62);
    Mu.live['a4'] = (Stage.getting, 0.35);
    Mu.live['a5'] = (Stage.looking, 0);
    for (final i in [6, 7, 8]) {
      Mu.looks['a$i'] = ('c', Mu.now);
    }
    Mu.looks['a9'] = ('x', Mu.now);
    Mu.looks['a10'] = ('u', Mu.now);
    Tunes.now.value = Song('a99', 'Blue Hour Radio', 'Cardinal Avenue', art: await pic(), ms: 214000);
    Mu.looks['a99'] = ('c', Mu.now);
    inMusic.value = true;
    await shot('mlisten', const Shell());
    musicTab.value = 2;
    await shot('mlibrary', const Shell());
    musicTab.value = 1;
    await shot('msearch', const Shell());
    musicTab.value = 0;
    await shot('mlist', const Shell(), then: () async {
      openMusic(t.element(find.byType(MusicMini)), ListPage(drive));
    });
    await shot('mlist2', const Shell(), then: () async {
      openMusic(t.element(find.byType(MusicMini)), ListPage(drive));
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 300));
      }
      await t.drag(find.byType(CustomScrollView).last, const Offset(0, -470));
      await t.pump(const Duration(milliseconds: 300));
    });
    await shot('mmenu', Scaffold(body: ListPage(drive)), then: () async => songMenu(t.element(find.byType(ListPage)), songs[3], inList: drive));
    await shot('mplayer', const MusicPlayerPage());
    Store.p.setString('mu_fresh', jsonEncode({drive.id: {'on': true, 'at': DateTime.now().millisecondsSinceEpoch, 'pool': [for (var i = 0; i < 14; i++) {'i': 'afresh$i', 't': ['Paper Lanterns', 'Slow Burn', 'Halfway Home', 'Static'][i % 4], 'a': ['Nova Kid', 'The Overpass', 'Juniper Lane'][i % 3] + (i > 2 ? ' $i' : ''), 'm': 201000}]}}));
    for (var i = 0; i < 5; i++) {
      Mu.looks['afresh$i'] = ('c', Mu.now);
    }
    Fresh.reload();
    await shot('menhance', Scaffold(body: ListPage(drive)));
    await shot('menhance2', Scaffold(body: ListPage(drive)), then: () async => t.drag(find.byType(CustomScrollView).last, const Offset(0, -520)));
    await shot('mfresh', Scaffold(body: FreshPage(drive)));
    await shot('fonts', Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(20), child: FontList(2, (_) {}))));
    await shot('reading', const ReadingSettings());
    Widget chrome() => Scaffold(
          backgroundColor: const Color(0xFFF4ECD8),
          body: Stack(fit: StackFit.expand, children: [
            const Padding(padding: EdgeInsets.fromLTRB(22, 100, 22, 0), child: Text('The tide had gone out further than anyone in the village could remember, and the children ran to see what it had left behind.', style: TextStyle(color: Color(0xFF3B2F2F), fontSize: 20, height: 1.6))),
            Positioned.fill(
              child: ReaderChrome(book: const Ebook(2, 'The Tide Between Us', 'Mara Quill', '', 'local:b1.html'), visible: true, chapter: 'Chapter 12: Low Water', place: '215 of 709', note: 'Print page 118 of 390', position: 0.3, onSeek: (_) {}, marked: false, onMark: () {}, onBookmarks: () {}, onLook: () {}, onChapters: () {}, onListen: () {}),
            ),
          ]),
        );
    await shot('readmenu', chrome());
    await shot('readlook', chrome(), then: () async {
      showLook(t.element(find.byType(ReaderChrome)), (again) => [
            const ThemeDots(),
            LookRow('Font', PillButton('Merriweather', icon: Icons.font_download_outlined, height: 46, onTap: () {})),
            LookRow('Text size', Row(children: [IconBox(Icons.remove, tip: 'Smaller text', onTap: () {}), const Expanded(child: Text('19', textAlign: TextAlign.center)), IconBox(Icons.add, tip: 'Bigger text', onTap: () {})])),
            LookRow('Spacing', Segments(const ['Tight', 'Normal', 'Loose'], 1, (_) {})),
            LookRow('Margins', Segments(const ['Narrow', 'Normal', 'Wide'], 1, (_) {})),
            LookRow('Pages', Segments(const ['Screen', 'Print', 'Match'], 1, (_) {})),
            const BrightnessRow(),
          ]);
    });
    await shot('mcar', const CarPage());
    await shot('mcombine', Scaffold(body: CombinePage(first: drive.id)), then: () async => t.tap(find.text('Gym')));
    Mu.look('a9', 'x', 'd');
    Mu.look(songs[5].id, 'x', 'n');
    await shot('mmissing', const Scaffold(body: SmartPage(3)));
    await shot('mdownloads', const Scaffold(body: MusicDownloads()));
    await shot('msettings', const Scaffold(body: MusicSettings()));
    for (var i = 0; i < 9; i++) {
      for (var k = 0; k < 14 - i; k++) {
        Mu.played(songs[i], songs[i].ms);
      }
    }
    await shot('mstats', const Scaffold(body: MusicStats()));
    await shot('msmart', const Scaffold(body: SmartPage(2)));
    musicTab.value = 2;
    await shot('mlibrary2', const Shell(), then: () async => t.drag(find.byType(CustomScrollView).last, const Offset(0, -400)));
    musicTab.value = 0;
    await shot('msettings2', const Scaffold(body: MusicSettings()), then: () async => t.drag(find.byType(CustomScrollView).last, const Offset(0, -520)));
    await shot('mdrawer', const Shell(), then: () async => t.tap(find.byTooltip('Menu').first));
    inMusic.value = false;
    Tunes.now.value = null;
    shellTab.value = 2;
    await shot('library', const Shell());
    await shot('scrolled', const Shell(), then: () async => t.drag(find.byType(CustomScrollView).last, const Offset(0, -620)));
    await shot('panel', const Shell(), then: () async => t.tap(find.byIcon(Icons.tune)));
    await shot('select', const Shell(), then: () async => LibView.select(shelfWorks(0).first));
    LibView.picked = null;
    await shot('both', const Shell(), then: () async => t.tap(find.text('The Hollow Crown of Winter').last));
    await shot('series', const ShelfPage('The Tidebound Saga'));
    await shot('fix', const FixPage());
    await shot('display', const DisplaySettings());
    Store.warmth = 0.7;
    Store.nightOn = true;
    Store.autoSaver = true;
    await shot('display2', const DisplaySettings(), then: () async => t.drag(find.byType(Scrollable).first, const Offset(0, -560)));
    await shot('listen', const ListeningScreen());
    shellTab.value = 0;
    await shot('marks', Scaffold(
        body: SafeArea(
            child: Wrap(spacing: 12, runSpacing: 12, children: [
      for (final (i, m) in const [
        BookMark(MarkKind.mine), BookMark(MarkKind.mine, phone: true), BookMark(MarkKind.reading, part: 0.78), BookMark(MarkKind.reading, part: 0.42, phone: true), //
        BookMark(MarkKind.downloading, part: 0.65), BookMark(MarkKind.finished), BookMark(MarkKind.finished, phone: true), BookMark(MarkKind.reading, part: 0.05),
      ].indexed)
        for (final w in [112.0, if (i < 7) 54.0])
          Stack(children: [
            Container(width: w, height: w * 1.5, decoration: BoxDecoration(color: [const Color(0xFFFAECE7), const Color(0xFF26215C), const Color(0xFFC04020)][i % 3], borderRadius: BorderRadius.circular(12))),
            Positioned(top: 5, right: 5, child: MarkDot(() => m, cover: w)),
          ]),
    ]))));
    await shot('home', const Shell());
    await shot('home2', const Shell(), then: () async => t.drag(find.byType(Scrollable).first, const Offset(0, -640)));
    await shot('menu', const Shell(), then: () async => t.tap(find.byIcon(Icons.menu).first));
    shellTab.value = 1;
    await shot('search', const Shell());
    for (final (n, w) in <(String, Widget)>[
      ('reading', const ReadingSettings()), ('audio', const AudioSettings()), ('stats', const StatsScreen()), ('homerows', const HomeRowSettings()), ('addons', const AddonSettings()), //
      ('torbox', const TorBoxSettings()), ('storage', const StorageSettings()), ('backup', const BackupSettings()), ('about', const AboutPage()), ('addbooks', const AddBooksScreen()),
      ('downloads', const DownloadsPage()), ('detail', EbookDetail(Store.ebooks().firstWhere((e) => e.id == 2))), ('adetail', AudioDetail(Store.library().firstWhere((b) => b.id == 'addon:y:0'))),
    ]) {
      await shot(n, w);
    }
    final cat = [for (var i = 0; i < 5; i++) CatBook(listed[i].book, year: 2015 + i, pages: 412, series: 'The Tidebound Saga', number: i + 1)];
    final saga = CatSeries('The Tidebound Saga', 'Mara Quill', cat);
    final top = cat[3];
    AddonSource src(String r, {String kind = 'torrent', int seeds = 40, int size = 2900000, List<String> files = const [], String lang = ''}) => AddonSource(const Addon('http://x/', 'x', 'X', '', '', [], false, true, sources: true), 'X', kind, 'http://x/$r', '', const [],
        release: r, seeders: seeds, size: size, files: files, pack: files.isNotEmpty, language: lang, indexer: 'Knaben', infoHash: r.hashCode.toRadixString(16).padLeft(40, '0'));
    SourceFeed feed() => SourceFeed([
          Stream.value([
            src('Saltwater Saints by Mara Quill (Retail) EPUB', lang: 'English'), src('Saltwater Saints - Mara Quill PDF', size: 9000000), src('Mara Quill - Saltwater Saints AZW3', seeds: 1), //
            src('Saltwater Saints by Mara Quill (Unabridged) read by Ana Reyes M4B', size: 612000000), src('Saltwater Saints (Graphic Audio) Mara Quill M4B', size: 480000000),
            src('The Tidebound Saga by Mara Quill', files: [for (var i = 0; i < 5; i++) 'p/0${i + 1} - ${names[i]}.epub'], size: 15000000),
          ])
        ], health: SourceHealth()..update('x', {'answered': ['Prowlarr Knaben', 'Jackett torrentscsv', 'Prowlarr 1337x'], 'waiting': [], 'failed': ['Prowlarr kickasstorrents.to'], 'slow': ['Jackett audiobookbay'], 'found': {'Prowlarr Knaben': 6, 'Jackett torrentscsv': 2, 'Prowlarr 1337x': 0}}));
    Widget page(List<Widget> l) => Stack(fit: StackFit.expand, children: [const ColoredBox(color: C.bg), Scaffold(backgroundColor: Colors.transparent, body: SafeArea(child: ListView(children: l)))]);
    await shot('results', page([TopMatch(top, mode: 0, open: false, onToggle: () {}), SeriesCard(saga, current: top), BookRows([CatBook(Ebook(77, 'Salt and Other Saints', 'P. Winters', listed[0].book.cover, 'ol:x'), year: 2011, pages: 288)])]));
    CopiesPanel panel(SourceFeed f) => CopiesPanel(f, title: 'Saltwater Saints', author: 'Mara Quill', cover: '', series: 'The Tidebound Saga', number: 4);
    await shot('copies', page([Padding(padding: const EdgeInsets.all(12), child: panel(feed()))]));
    await shot('allcopies', page([Padding(padding: const EdgeInsets.all(12), child: panel(feed()))]), then: () async {
      await t.tap(find.textContaining('unavailable'));
      await t.tap(find.textContaining('All copies'));
      await t.pump(const Duration(milliseconds: 300));
      t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(420);
    });
    SeriesGet whole() => SeriesGet.of('The Tidebound Saga', [for (var i = 0; i < 5; i++) (book: listed[i].book, number: i + 1.0, year: 2015, ebook: i < 2, audio: false)]);
    await shot('whole1', WholeSeriesPage(whole()));
    final going = whole()..step = Step.getting;
    for (final (i, b) in going.books.indexed) {
      b.on = !b.audio;
      if (i == 4) b.state = Got.added;
      if (i == 6) {
        b.state = Got.getting;
        b.note = 'TorBox is downloading it, 40%';
        b.progress = 0.4;
      }
      if (i == 8) b.state = Got.waiting;
    }
    await shot('whole2', WholeSeriesPage(going));
    SeriesGet.current.value = going;
    shellTab.value = 2;
    await shot('wholebar', const Shell());
    SeriesGet.current.value = null;
    final over = whole()..step = Step.done;
    for (final (i, b) in over.books.indexed) {
      if (b.state == Got.have) continue;
      b.state = i == 8 || i == 7 ? Got.none : Got.added;
      if (b.state == Got.none) b.note = 'No ${b.audio ? 'audiobook' : 'ebook'} found that is clearly this book';
    }
    await shot('whole3', WholeSeriesPage(over));
    await shot('linkcard', page(const [LinkCard('magnet:?xt=urn:btih:0123456789012345678901234567890123456789&dn=Dune+by+Frank+Herbert')]));
    Audio.chapters = [for (var i = 1; i <= 20; i++) Chapter('Chapter $i', 'http://x/$i.mp3')];
    Audio.current.value = Store.library().firstWhere((b) => b.id == 'addon:y:0');
    await shot('player', const PlayerScreen());
    Audio.current.value = null;
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(seconds: 10));
    }
  });
}
