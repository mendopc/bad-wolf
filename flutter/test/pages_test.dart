import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:bad_wolf/catalog.dart';
import 'package:bad_wolf/comfort.dart';
import 'package:bad_wolf/data.dart';
import 'package:bad_wolf/find.dart';
import 'package:bad_wolf/library.dart';
import 'package:bad_wolf/marks.dart';
import 'package:bad_wolf/packs.dart';
import 'package:bad_wolf/main.dart';
import 'package:bad_wolf/menu.dart';
import 'package:bad_wolf/pages.dart';
import 'package:bad_wolf/player.dart';
import 'package:bad_wolf/screens.dart';
import 'package:bad_wolf/sources.dart';
import 'package:bad_wolf/bookshelf.dart';
import 'package:bad_wolf/readlog.dart';
import 'package:bad_wolf/stats.dart';
import 'package:bad_wolf/storage.dart';
import 'package:bad_wolf/ui.dart';
import 'package:bad_wolf/whole.dart';
import 'package:bad_wolf/reader.dart';
import 'package:flutter/material.dart' hide Step;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

// Draws the pages at iPhone sizes. A row that doesn't fit its space, or a page that fails to build, fails the test.

const addon = Addon('http://x/manifest.json', 'x', 'X', '', '', [], true, true, sources: true);
AddonSource copy(int i, String detail, {String kind = 'magnet', int? seeders, int? size}) => AddonSource(
    addon, 'Prowlarr · A Rather Long Indexer Name $i', kind, 'http://x/$i', detail, const [],
    infoHash: kind == 'magnet' ? '$i'.padLeft(40, '0') : '', seeders: seeders, size: size);

Future<void> prefs({bool full = false}) async {
  SharedPreferences.setMockInitialValues({});
  Store.p = await SharedPreferences.getInstance();
  Store.docs = Directory.systemTemp.path;
  Stats.init();
  shellTab.value = 0;
  libraryKind.value = 0;
  LibView.picked = null;
  LibView.searching = false;
  LibView.clear();
  // Nothing here should depend on the network: rows from the web are off.
  for (final r in homeRows()) {
    if (r.load != null) Store.setRowHidden(r.key, true);
  }
  if (!full) return;
  for (var i = 1; i <= 9; i++) {
    Store.addEbook(Ebook(i, 'A Book With Quite a Long Title Indeed, Volume $i', 'An Author With a Long Name', '', i.isEven ? 'local:imports/book$i/book.html' : 'apple:$i'));
    Store.setProgress(i, i / 10);
  }
  for (var i = 1; i <= 4; i++) {
    Store.addBook(Book('addon:x:$i', 'An Audiobook With Quite a Long Title, Part $i', 'A Narrated Author'));
    Store.setChapterCount('addon:x:$i', 20);
    Store.saveAudioProgress('addon:x:$i', i, 5000);
  }
}

void Function(String) _say = (_) {}; // what the page tells the reader
final _ran = <String>[]; // what the reader tells the page

/// A web page that never loads: enough to draw the reader around it.
class FakeWeb extends WebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams p) => _FakeController(p);
  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(PlatformNavigationDelegateCreationParams p) => _FakeNav(p);
  @override
  PlatformWebViewWidget createPlatformWebViewWidget(PlatformWebViewWidgetCreationParams p) => _FakeWidget(p);
}

class _FakeController extends PlatformWebViewController {
  _FakeController(super.params) : super.implementation();
  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
  @override
  Future<void> setJavaScriptMode(JavaScriptMode m) async {}
  @override
  Future<void> setBackgroundColor(Color c) async {}
  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams p) async => _say = (m) => p.onMessageReceived(JavaScriptMessage(message: m));
  @override
  Future<void> setPlatformNavigationDelegate(PlatformNavigationDelegate h) async {}
  @override
  Future<void> loadFile(String f) async {}
  @override
  Future<void> loadRequest(LoadRequestParams p) async {}
  @override
  Future<void> runJavaScript(String s) async => _ran.add(s);
  @override
  Future<void> enableZoom(bool e) async {}
  @override
  Future<void> setVerticalScrollBarEnabled(bool e) async {}
  @override
  Future<void> setHorizontalScrollBarEnabled(bool e) async {}
}

class _FakeNav extends PlatformNavigationDelegate {
  _FakeNav(super.params) : super.implementation();
  @override
  Future<void> setOnPageFinished(PageEventCallback f) async {}
  @override
  Future<void> setOnPageStarted(PageEventCallback f) async {}
  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback f) async {}
  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback f) async {}
  @override
  Future<void> setOnProgress(ProgressCallback f) async {}
}

class _FakeWidget extends PlatformWebViewWidget {
  _FakeWidget(super.params) : super.implementation();
  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

Future<void> phone(WidgetTester t, Widget w, {Size size = const Size(375, 667)}) async {
  t.view.physicalSize = size * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
      theme: appTheme(), builder: (c, child) => MediaQuery.withClampedTextScaling(minScaleFactor: 1.25, maxScaleFactor: 1.25, child: child!), home: w));
  for (var i = 0; i < 4; i++) {
    await t.pump(const Duration(milliseconds: 300));
  }
}

/// Lets every wait and retry run out, so nothing is left ticking.
Future<void> done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  for (var i = 0; i < 14; i++) {
    await t.pump(const Duration(seconds: 10));
  }
}

Future<void> scrollAll(WidgetTester t) async {
  final v = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
  if (v.evaluate().isEmpty) return;
  for (var i = 0; i < 8; i++) {
    await t.drag(v.first, const Offset(0, -500), warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 200));
  }
}

/// The test font is twice as wide as a real one: use the real one, so only real problems show.
Future<void> realFonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  final f = FontLoader('Roboto');
  for (final n in ['Regular', 'Medium', 'Bold']) {
    f.addFont(File('$dir/Roboto-$n.ttf').readAsBytes().then((b) => ByteData.sublistView(b)));
  }
  await f.load();
}

void main() {
  setUpAll(realFonts);
  for (final full in [false, true]) {
    testWidgets('the app: every tab and the menu (${full ? 'full' : 'empty'} library)', (t) async {
      await prefs(full: full);
      await phone(t, const Shell());
      expect(find.text('Your collections', skipOffstage: false), findsOneWidget);
      expect(find.text(full ? 'Resume' : 'Find a book'), findsWidgets);
      await scrollAll(t);
      await t.tap(find.text('Search').last);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Browse'), findsOneWidget);
      await t.tap(find.text('Library').last);
      await t.pump(const Duration(milliseconds: 400));
      if (full) {
        expect(find.text('Continue', skipOffstage: false), findsOneWidget);
        for (final grid in [false, true]) {
          Store.libraryGrid = grid;
          refreshApp();
          await t.pump(const Duration(milliseconds: 300));
          await scrollAll(t);
        }
      } else {
        expect(find.text('Your library is empty'), findsOneWidget);
      }
      await t.tap(find.byIcon(Icons.menu));
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.byType(SideMenu), findsOneWidget);
      expect(find.text('COLLECTIONS'), findsOneWidget);
      await t.tap(find.descendant(of: find.byType(SideMenu), matching: find.text('Audiobooks')));
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 500));
      expect((shellTab.value, libraryKind.value), (2, 2));
      await done(t);
    });
  }

  testWidgets('settings pages, stats and downloads', (t) async {
    await prefs(full: true);
    for (final w in const [ReadingSettings(), DisplaySettings(), AudioSettings(), StatsScreen(), HomeRowSettings(), AddonSettings(), TorBoxSettings(), StorageSettings(), BackupSettings(), ProblemsPage(), AboutPage(), GenrePage('Horror', 1, 'horror', Colors.red), DownloadsPage(), AddBooksScreen(), FilesPage('')]) {
      await phone(t, w);
      await scrollAll(t);
      expect(t.takeException(), isNull, reason: '${w.runtimeType}');
    }
    await done(t);
  });

  testWidgets('copies: tabs, filters and details', (t) async {
    await prefs();
    final health = SourceHealth()
      ..update('x', {
        'answered': ['Prowlarr Knaben', 'Prowlarr 1337x'],
        'waiting': ['Jackett · audiobookbay'],
        'failed': ['Prowlarr kickasstorrents.to'],
        'found': {'Prowlarr Knaben': 5, 'Prowlarr 1337x': 0},
      });
    final feed = SourceFeed([
      Stream.value([
        copy(1, 'EPUB  ·  Dune by Frank Herbert (Retail) EPUB', seeders: 40, size: 900000),
        copy(2, 'EPUB  ·  Frank Herbert - Dune (1965) (Illustrated Deluxe Anniversary Edition) (Retail) EPUB', seeders: 4, size: 2900000),
        copy(3, 'EPUB  ·  Dune Volumes 1 - 6 - Frank Herbert', seeders: 90, size: 5900000),
        copy(4, 'EPUB  ·  Prelude to Dune complete series by Frank Herbert [EPUB, AZW3]', seeders: 90, size: 5900000),
        copy(5, 'EPUB  ·  Dune Messiah by Frank Herbert EPUB', seeders: 90, size: 700000),
        copy(20, 'PDF  ·  Dune by Frank Herbert PDF', kind: 'nzb', seeders: 5, size: 9000000),
        copy(21, 'M4B  ·  Dune (Unabridged) read by Scott Brick M4B', seeders: 30, size: 700000000),
      ])
    ], health: health);
    await phone(t, Scaffold(body: ListView(padding: const EdgeInsets.all(12), children: [CopiesPanel(feed, title: 'Dune', author: 'Frank Herbert', cover: '', pages: 604)])));
    // First one answer per kind, and the pack that lets you choose.
    expect(find.text('Best ebook'), findsOneWidget);
    expect(find.text('Best audiobook'), findsOneWidget);
    expect(find.text('Get ebook'), findsOneWidget);
    expect(find.textContaining('Read by Scott Brick'), findsOneWidget);
    expect(find.text('Choose books'), findsOneWidget);
    expect(find.textContaining('Dune Volumes 1'), findsNothing);
    expect(find.text('Filters'), findsNothing);
    await t.tap(find.textContaining('1 unavailable'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('kickasstorrents'), findsOneWidget);
    expect(find.text('5 found'), findsOneWidget);
    expect(find.text('Nothing found'), findsOneWidget);
    await t.tap(find.textContaining('1 unavailable'));
    await t.pump(const Duration(milliseconds: 300));
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(f);
      await t.pump(const Duration(milliseconds: 100));
      await t.pump(const Duration(milliseconds: 500));
    }

    await tap(find.textContaining('All copies'));
    expect(find.text('Ebook  3'), findsOneWidget);
    expect(find.text('Audiobook  1'), findsOneWidget);
    await tap(find.text('Series packs (2)'));
    expect(find.textContaining('Dune Volumes 1'), findsOneWidget);
    expect(find.text('Choose'), findsWidgets);
    await tap(find.text('Series packs (2)'));
    await tap(find.text('Filters'));
    await tap(find.text('Usenet (1)'));
    await tap(find.text('Show 1 copy'));
    expect(find.text('Filters (1)'), findsOneWidget);
    await tap(find.text('Clear'));
    await tap(find.text('Audiobook  1'));
    expect(find.text('Scott Brick'), findsOneWidget);
    expect(find.text('Unabridged'), findsOneWidget);
    await tap(find.textContaining('Dune (Unabridged)').last);
    expect(find.text('Get this copy'), findsOneWidget);
    await done(t);
  });

  testWidgets('a book in a pack, recordings to pick, and copies from an earlier search', (t) async {
    await prefs();
    const inside = ['Sarah J. Maas/01 - A Court of Thorns and Roses.epub', 'Sarah J. Maas/02 - A Court of Mist and Fury.epub', 'Sarah J. Maas/03 - A Court of Wings and Ruin.epub'];
    AddonSource src(String name, {List<String> files = const [], int size = 900000, String kind = 'torrent'}) => AddonSource(
        const Addon('http://x/', 'x', 'X', '', '', [], false, true, sources: true), 'X', kind, 'http://x/${name.hashCode}', '', const [], release: name, files: files, pack: files.isNotEmpty, seeders: 20, size: size, infoHash: name.hashCode.toRadixString(16).padLeft(40, '0'));
    final feed = SourceFeed([
      Stream.value([
        src('A Court of Thorns and Roses Series by Sarah J. Maas', files: inside),
        src('A Court of Mist and Fury by Sarah J. Maas (Unabridged) M4B', size: 600000000),
        src('A Court of Mist and Fury (Graphic Audio) by Sarah J. Maas M4B', size: 500000000),
      ])
    ]);
    await phone(t, Scaffold(body: ListView(children: [CopiesPanel(feed, title: 'A Court of Mist and Fury', author: 'Sarah J. Maas', cover: '', series: 'A Court of Thorns and Roses')])));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Inside a 3-book pack. Only this book is added.'), findsOneWidget);
    expect(find.text('Get this book'), findsOneWidget);
    expect(find.text('Regular'), findsOneWidget);
    await t.tap(find.text('Dramatized').first);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Graphic Audio'), findsOneWidget);
    // The same copies come back from the phone, and the sentence says so.
    final f = src('Dune by Frank Herbert EPUB');
    final back = AddonSource.fromJson(jsonDecode(jsonEncode(f.toJson())) as Map);
    expect((back.release, back.infoHash, back.size, back.kind), (f.release, f.infoHash, f.size, f.kind));
    await done(t);
  });

  testWidgets('a pasted link asks before it does anything', (t) async {
    await prefs();
    await phone(t, const Scaffold(body: SearchScreen()));
    await t.enterText(find.byType(TextField), 'magnet:?xt=urn:btih:0123456789012345678901234567890123456789&dn=Dune+by+Frank+Herbert');
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Magnet link'), findsOneWidget);
    expect(find.text('Send to TorBox'), findsOneWidget);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Magnet link'), findsOneWidget);
    expect(Store.recentSearches(), isEmpty);
    await done(t);
  });

  testWidgets('results: one best match, its series, and only what fits', (t) async {
    await prefs();
    CatBook b(int id, String title, String author, {String series = '', int? n}) => CatBook(Ebook(id, title, author, '', 'ol:/works/$id'), series: series, number: n);
    final dune = b(1, 'Dune', 'Frank Herbert', series: 'Dune', n: 1), two = b(2, 'Dune Messiah', 'Frank Herbert', series: 'Dune', n: 2);
    final guide = b(3, 'Dune Study Guide', 'Somebody'), other = b(4, 'Dunes of Mars', 'P. Other');
    final s = CatSeries('Dune', 'Frank Herbert', [dune, two]);
    final r = sortResults('dune', [dune, two, guide, other], [s]);
    expect(r.top, dune);
    expect(r.series, s);
    expect(r.more, [other]);
    Store.addEbook(const Ebook(88, 'Dune', 'Frank Herbert', '', 'local:d.html'));
    await phone(t, Scaffold(body: ListView(children: [TopMatch(dune, mode: 0, open: false, onToggle: () {}), SeriesCard(s, current: dune)])));
    expect(find.text('BEST MATCH'), findsOneWidget);
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('2 books  ·  you have 1'), findsOneWidget);
    await phone(t, SeriesPacksPage(s));
    await done(t);
  });

  testWidgets('a whole series: pick, look, check, get, and what is missing', (t) async {
    await prefs();
    final had = SeriesGet.feedFor, hadFetch = SeriesGet.fetch;
    AddonSource src(String name, {List<String> files = const [], int size = 900000}) => AddonSource(
        const Addon('http://x/', 'x', 'X', '', '', [], false, true, sources: true), 'X', 'torrent', 'http://x/${name.hashCode}', '', const [], release: name, files: files, pack: files.isNotEmpty, seeders: 20, size: size, infoHash: name.hashCode.toRadixString(16).padLeft(40, '0'));
    final asked = <String>[];
    SeriesGet.feedFor = (e, audio, health) {
      asked.add('${audio ? 'a' : 'e'}:${e.title}');
      return SourceFeed([
        Stream.value([
          if (e.title == 'Shift') src(audio ? 'Shift by Hugh Howey (Unabridged) M4B' : 'Shift by Hugh Howey EPUB', size: audio ? 500000000 : 900000),
          if (e.title == 'Shift') src('Shift by Hugh Howey German EPUB'),
          if (e.title == 'Dust' && !audio) src('Dust by Hugh Howey EPUB'),
        ])
      ], audio: audio, health: health);
    };
    SeriesGet.fetch = (g, b) async {
      if (b.title == 'Dust') throw Exception('HTTP 500');
    };
    Ebook b(int i, String n) => Ebook(i, n, 'Hugh Howey', '', 'ol:$i');
    final g = SeriesGet.of('Silo', [
      (book: b(1, 'Wool'), number: 1, year: 2011, ebook: true, audio: false),
      (book: b(2, 'Shift'), number: 2, year: 2012, ebook: false, audio: false),
      (book: b(3, 'In the Air'), number: 2.5, year: 2012, ebook: false, audio: false),
      (book: b(4, 'Dust'), number: 3, year: 2013, ebook: false, audio: false),
    ]);
    await phone(t, WholeSeriesPage(g));
    expect(find.text('#2.5  In the Air'), findsOneWidget);
    expect(find.textContaining('Wool'), findsNothing); // starts on ebooks, and that one is here
    expect(find.text('Find these 2'), findsOneWidget); // the short story isn't ticked
    await t.tap(find.text('Both'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Find these 5'), findsOneWidget);
    await t.ensureVisible(find.text('Find these 5'));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('Find these 5'));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('STEP 1 OF 2: FINDING COPIES'), findsOneWidget);
    expect(find.text('Now looking for'), findsOneWidget);
    expect(SeriesGet.current.value, g);
    for (var i = 0; i < 1200 && g.step == Step.searching; i++) {
      await t.pump(const Duration(milliseconds: 500));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    }
    expect(g.step, Step.review);
    expect(asked, ['a:Wool', 'e:Shift', 'a:Shift', 'e:Dust', 'a:Dust']);
    expect([for (final x in g.wanted) x.state], [Got.none, Got.found, Got.found, Got.found, Got.none]);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Found 3 of 5. Have a look, then get them all. Untick any that look wrong.'), findsOneWidget);
    // It is remembered, also when the app closes.
    expect(Store.p.getString('whole_series'), contains('Silo'));
    await g.get();
    expect(g.step, Step.done);
    await t.pump(const Duration(milliseconds: 300));
    expect([for (final o in g.outcome) (o.audio, o.have, o.total)], [(false, 2, 3), (true, 1, 3)]);
    expect(find.text('Some books are still missing'), findsOneWidget);
    expect(find.text('2 of 3'), findsOneWidget);
    expect(find.textContaining('TorBox answered with an error'), findsOneWidget);
    expect(find.text('Try the missing ones again', skipOffstage: false), findsOneWidget);
    SeriesGet.close();
    expect(Store.p.getString('whole_series'), isNull);
    SeriesGet.feedFor = had;
    SeriesGet.fetch = hadFetch;
    await done(t);
  });

  testWidgets('a copy that failed in TorBox: the next one is used, and it is not picked again', (t) async {
    await prefs();
    final had = SeriesGet.fetch;
    AddonSource src(String name) => AddonSource(const Addon('http://x/', 'x', 'X', '', '', [], false, true, sources: true), 'X', 'nzb', 'http://x/$name', '', const [], release: name, size: 900000);
    final bad = src('The Demigod Files by Rick Riordan EPUB'), good = src('The Demigod Files - Rick Riordan epub');
    WantedBook book(String n, List<AddonSource> l) => WantedBook(n, 'Rick Riordan', '', null, false, state: Got.found)..copies = [for (final s in l) Copy(RankedSource(s, Speed.usenet, 0))];
    final used = <String>[];
    SeriesGet.fetch = (g, b) async {
      used.add(b.copy!.r.src.release);
      if (b.copy!.r.src.release == bad.release) throw const TorBoxFailed('failed (Aborted, cannot be completed - https://sabnzbd.org/not-complete)', 'usenet');
    };
    final g = SeriesGet('Percy Jackson', [book('The Demigod Files', [bad, good]), book('Greek Gods', [bad])]);
    await g.get();
    expect(used, [bad.release, good.release, bad.release]);
    expect([for (final b in g.books) b.state], [Got.added, Got.failed]);
    expect(g.books[0].note, contains('another copy'));
    expect(g.books[1].note, startsWith('This copy is broken'));
    expect(BadCopies.has(bad), isTrue);
    expect(BadCopies.has(good), isFalse);
    // The same search again: the broken copy is left out.
    final feed = SourceFeed([Stream.value([bad])]);
    await t.pump(const Duration(milliseconds: 300));
    expect(copiesOf(feed, title: 'The Demigod Files', author: 'Rick Riordan'), isEmpty);
    expect(copiesOf(feed, title: 'The Demigod Files', author: 'Rick Riordan', broken: true), hasLength(1));
    expect(TorBoxFailed.isFailed('completed'), isFalse);
    expect(TorBoxFailed.isFailed('downloading'), isFalse);
    SeriesGet.close();
    SeriesGet.fetch = had;
    await done(t);
  });

  testWidgets('labels sit in the middle of their buttons', (t) async {
    await prefs();
    await phone(t, Scaffold(body: Column(children: [
      Segments(const ['Both', 'Ebooks', 'Audiobooks'], 0, (_) {}, icons: const [Icons.abc, Icons.menu_book, Icons.headphones]),
      Segments(const ['Newest', 'Title'], 1, (_) {}),
      PillButton('Plain', onTap: () {}),
      PillButton('Main', primary: true, icon: Icons.check, onTap: () {}),
      Row(children: [PillButton('Small', height: 40, icon: Icons.download, onTap: () {})]),
      pickChip('Chip', true, () {}, icon: Icons.bolt),
      IconBox(Icons.menu, tip: 'Menu', onTap: () {}),
    ])));
    void middle(Finder label, Finder box) => expect((t.getCenter(label).dy - t.getCenter(box).dy).abs(), lessThan(1.6), reason: '$label');
    for (final (s, b) in [('Both', 0), ('Ebooks', 0), ('Audiobooks', 0), ('Newest', 1), ('Title', 1)]) {
      middle(find.text(s), find.byType(Segments).at(b));
    }
    for (final s in ['Plain', 'Main', 'Small']) {
      final box = find.ancestor(of: find.text(s), matching: find.byType(PillButton));
      middle(find.text(s), box);
    }
    expect((t.getCenter(find.text('Plain')).dx - t.getCenter(find.ancestor(of: find.text('Plain'), matching: find.byType(PillButton))).dx).abs(), lessThan(1.6));
    middle(find.text('Chip'), find.ancestor(of: find.text('Chip'), matching: find.byType(InkWell)));
    middle(find.byIcon(Icons.menu), find.byType(IconBox));
    await done(t);
  });

  testWidgets('a search in progress says so', (t) async {
    await prefs();
    final c = StreamController<List<AddonSource>>();
    final feed = SourceFeed([c.stream]);
    await phone(t, Scaffold(body: ListView(children: [CopiesPanel(feed, title: 'Jersey', author: 'Sonia Hillsdon', cover: '')])));
    expect(find.textContaining('Searching for'), findsOneWidget);
    expect(find.text('Looking for copies\u2026'), findsNWidgets(2));
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    await c.close();
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Searching for'), findsNothing);
    expect(find.textContaining("don't have this book"), findsOneWidget);
    await done(t);
  });

  testWidgets('an addon that cannot be reached is not reported as no copies', (t) async {
    await prefs();
    final feed = SourceFeed([Stream<List<AddonSource>>.error(Exception('off'))]);
    await phone(t, Scaffold(body: ListView(children: [CopiesPanel(feed, title: 'Dune', author: 'Frank Herbert', cover: '')])));
    expect(find.textContaining("Couldn't reach your addon"), findsOneWidget);
    await done(t);
  });

  testWidgets('book rows open in place, and book pages draw', (t) async {
    await prefs(full: true);
    final b = CatBook(const Ebook(77, 'Dune Messiah, with a Very Long Title to Wrap Over Several Lines', 'Frank Herbert', '', 'ol:/works/OL1W'), year: 1969, pages: 279, series: 'Dune Chronicles', number: 2);
    await phone(t, Scaffold(body: ListView(children: [BookRows([b])])));
    expect(find.textContaining('about 279 pages'), findsOneWidget);
    await t.tap(find.textContaining('Dune Messiah'));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('About this book'), findsOneWidget);
    await phone(t, EbookDetail(Store.ebooks().firstWhere((e) => e.isLocal)));
    await scrollAll(t);
    await phone(t, EbookDetail(b.e));
    await scrollAll(t);
    await phone(t, AuthorPage('Frank Herbert'));
    await phone(t, SeriesPage(CatSeries('Dune Chronicles', 'Frank Herbert', [b])));
    await done(t);
  });

  testWidgets('searching with no connection says so and offers files by title', (t) async {
    await prefs();
    await phone(t, const Scaffold(body: SearchScreen()));
    await t.enterText(find.byType(TextField), 'dune');
    await t.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(seconds: 3));
    }
    expect(find.text('No book by that name'), findsOneWidget);
    expect(find.text('Find files by title'), findsOneWidget);
    expect(Store.recentSearches(), ['dune']);
    await done(t);
  });

  testWidgets('player', (t) async {
    await prefs(full: true);
    Audio.chapters = [for (var i = 1; i <= 30; i++) Chapter('Chapter $i with a fairly long name to fit in', 'http://x/$i.mp3')];
    Audio.current.value = const Book('addon:x:1', 'An Audiobook With Quite a Long Title, Part 1', 'A Narrated Author');
    await phone(t, const PlayerScreen());
    await scrollAll(t);
    expect(find.text('Sleep'), findsOneWidget);
    await t.tap(find.text('Chapters'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Chapter 2 with'), findsWidgets);
    await phone(t, const Scaffold(body: MiniPlayer()));
    expect(find.textContaining('An Audiobook With'), findsOneWidget);
    Audio.current.value = null;
    await done(t);
  });

  testWidgets('a page that breaks shows a way back', (t) async {
    await prefs();
    await phone(t, Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const BrokenPage())), child: const Text('open'))))));
    await t.tap(find.text('open'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 700));
    await t.tap(find.text('Go back'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 700));
    expect(find.text('open'), findsOneWidget);
    await phone(t, const Scaffold(body: Column(children: [BrokenPage()])));
    expect(find.textContaining("couldn't be shown"), findsOneWidget);
    await done(t);
  });

  testWidgets('every kind of book opens from Home, with an addon and a TorBox key', (t) async {
    WebViewPlatform.instance = FakeWeb();
    await prefs();
    Store.apiKey = 'test';
    Store.p.setString('addons', '[{"url":"http://10.0.0.9:7171/x/manifest.json","on":true,"manifest":{"id":"local.x","name":"X","search":true,"sources":true}}]');
    expect(Addons.enabled().length, 1);
    const cover = 'https://example.com/c.jpg';
    AppleBooks.released['apple:5'] = DateTime(2020, 5, 5);
    final ebooks = [
      const Ebook(5, 'Dune', 'Frank Herbert', cover, 'apple:5'),
      const Ebook(6, 'Dune Messiah', 'Frank Herbert', cover, 'ol:/works/OL2W'),
      const Ebook(7, 'Children of Dune', 'Frank Herbert', cover, 'local:imports/book7/book.html'),
      const Ebook(8, 'Heretics of Dune', '', 'file:imports/book8/c.png', 'pdf:imports/book8/book.pdf'),
      const Ebook(9, 'God Emperor of Dune', 'In your TorBox', '', 'tbx:torrents:12:3'),
      const Ebook(10, 'A Free Book', 'Jane Austen', cover, 'https://www.gutenberg.org/ebooks/1342.html.images'),
      const Ebook(11, 'An Addon Book', 'Somebody', cover, 'addon:local.x:r_1'),
    ];
    final audio = [
      const Book('tbx:torrents:44', 'An Audiobook', 'In your TorBox'),
      const Book('tbx:usenet:45:f1', 'Part of a Pack', 'Somebody'),
      const Book('dune_librivox', 'A Free Audiobook', 'Somebody'),
    ];
    for (final e in ebooks) {
      Store.addEbook(e);
      Store.setProgress(e.id, 0.3);
      await phone(t, EbookDetail(e));
      await scrollAll(t);
      expect(t.takeException(), isNull, reason: 'page of ${e.url}');
    }
    for (final b in audio) {
      Store.addBook(b);
      Store.saveAudioProgress(b.id, 1, 5000);
      await phone(t, AudioDetail(b));
      await scrollAll(t);
      expect(t.takeException(), isNull, reason: 'page of ${b.id}');
    }
    for (final e in ebooks.where((e) => e.url.startsWith('local:') || e.url.startsWith('http'))) {
      await phone(t, EpubReader(e));
      expect(t.takeException(), isNull, reason: 'reader of ${e.url}');
    }
    await phone(t, const Shell());
    expect(t.takeException(), isNull, reason: 'Home');
    // Tap the big card itself, then its Resume button.
    await t.tap(find.textContaining('KEEP').first);
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 700));
    expect(t.takeException(), isNull, reason: 'after tapping the card');
    await done(t);
  });

  testWidgets('night and battery options, in the settings and in the reader', (t) async {
    await prefs();
    Store.nightOn = true;
    Store.autoSaver = true;
    Store.softText = true;
    Store.warmth = 0.6;
    Store.extraDim = 0.5;
    await phone(t, const DisplaySettings());
    await scrollAll(t);
    expect(find.textContaining('Listening', skipOffstage: false), findsNothing);
    for (var i = 0; i < readerThemes.length; i++) {
      Comfort.pick(i);
      expect(Comfort.page.length + Comfort.ink.length, 14);
      Comfort.filter(pages: true);
    }
    Comfort.pick(3);
    expect(Comfort.page, '#000000');
    WebViewPlatform.instance = FakeWeb();
    await phone(t, const EpubReader(Ebook(5, 'Dune', 'Frank Herbert', '', 'https://example.com/x')));
    showNightSheet(t.element(find.byType(EpubReader)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Night schedule'), findsOneWidget);
    await t.drag(find.byType(Slider).last, const Offset(40, 0));
    await t.pump(const Duration(milliseconds: 300));
    expect(t.takeException(), isNull);
    await phone(t, const Lite(on: true, child: Shell()));
    await phone(t, const ListeningScreen());
    expect(find.text('Nothing playing'), findsOneWidget);
    await done(t);
  });

  testWidgets('fonts: each book keeps its own look, and the list opens in the reader', (t) async {
    await prefs();
    Store.p.remove('bk_locked');
    Store.p.remove('bk_5_font');
    Store.p.remove('bk_5_size');
    const e = Ebook(5, 'Dune', 'Frank Herbert', '', 'https://example.com/x');
    Store.fontSize = 24;
    Store.font = 1;
    WebViewPlatform.instance = FakeWeb();
    await phone(t, const EpubReader(e));
    // The general settings change: this book doesn't.
    Store.fontSize = 14;
    Store.font = 3;
    expect(Store.bookInt(5, 'size', Store.fontSize), 24);
    expect(Store.bookInt(5, 'font', Store.font), 1);
    expect(Store.bookInt(6, 'font', Store.font), 3);
    final button = find.text('Sans', skipOffstage: false);
    if (button.evaluate().isNotEmpty) await t.tap(button.first, warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 600));
    expect(t.takeException(), isNull);
    await done(t);
    for (final i in [0, 2, 6]) {
      await phone(t, Scaffold(body: SingleChildScrollView(child: FontList(i, (_) {}))));
      expect(find.text('Literata'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    // Books from before this was kept stay as they are too.
    Store.addEbook(const Ebook(8, 'Old', 'Somebody', '', 'https://example.com/y'));
    Store.setProgress(8, 0.4);
    Store.p.remove('bk_locked');
    Store.lockOpened();
    expect(Store.bookInt(8, 'font', 0), 3);
    await done(t);
  });

  testWidgets('the reading menu: jump and go back, the battery button, and Look', (t) async {
    await prefs();
    Store.theme = 1;
    Store.brightness = 0.6;
    WebViewPlatform.instance = FakeWeb();
    await phone(t, const EpubReader(Ebook(5, 'A Book With Quite a Long Title for a Phone', 'Frank Herbert', '', 'https://example.com/x')));
    _say('p:4:300::');
    _say('t:mid');
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('5 of 300'), findsOneWidget);
    await t.tap(find.text('Go back'), warnIfMissed: false);
    await t.drag(find.byType(Slider).first, const Offset(60, 0));
    await t.pump(const Duration(milliseconds: 200));
    expect(_ran.last, isNot(contains('bwGo(4)')));
    _say('p:200:300::');
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(find.text('Go back'));
    await t.pump(const Duration(milliseconds: 100));
    expect(_ran.last, contains('bwGo(4)'));
    await t.tap(find.byTooltip('Battery saver'));
    await t.pump(const Duration(milliseconds: 300));
    expect((Store.batterySaver, Comfort.theme), (true, 5));
    expect(Store.brightness, lessThan(0.2));
    expect(sleepMinutes, lessThan(3));
    await t.tap(find.byTooltip('Battery saver is on'));
    await t.pump(const Duration(milliseconds: 300));
    expect((Store.batterySaver, Comfort.theme, Store.brightness), (false, 1, 0.6));
    await t.tap(find.text('Look'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Margins'), findsOneWidget);
    await t.tap(find.text('Loose'));
    await t.pump(const Duration(milliseconds: 300));
    expect(Store.bookInt(5, 'spacing', 0), 2);
    expect(t.takeException(), isNull);
    await done(t);
    // Lying down, and with the battery saver on by itself.
    await phone(t, const EpubReader(Ebook(5, 'Dune', 'Frank Herbert', '', 'https://example.com/x')), size: const Size(667, 375));
    _say('p:4:300::');
    _say('t:mid');
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text('Look'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 500));
    expect(t.takeException(), isNull);
    await done(t);
  });

  testWidgets('covers know which books are yours', (t) async {
    await prefs();
    Item shop(int id, String title, String who) => Item.e(Ebook(id, title, who, '', 'apple:$id'));
    Store.addEbook(const Ebook(901, 'A Game of Thrones', 'George R. R. Martin', '', 'local:got.html'));
    Store.addEbook(const Ebook(902, 'Dune', 'Frank Herbert', '', 'apple:902'));
    Store.addBook(const Book('addon:x:9', 'Dune', 'Frank Herbert'));
    Store.addEbook(const Ebook(903, 'It', '', '', 'local:it.html'));
    refreshApp();
    expect(mineOf(shop(1, 'A Game of Thrones', 'George R.R. Martin'))?.e?.id, 901);
    expect(mineOf(shop(2, 'A Game of Thrones (A Song of Ice and Fire, Book 1)', 'George R.R. Martin'))?.e?.id, 901);
    expect(mineOf(shop(3, 'Dune: Movie Tie-In Edition', 'Frank Herbert'))?.both, isTrue);
    expect(mineOf(shop(902, 'Dune', 'Frank Herbert'))?.both, isTrue);
    expect(mineOf(shop(4, 'Dune Messiah', 'Frank Herbert')), isNull);
    expect(mineOf(shop(5, 'A Clash of Kings', 'George R.R. Martin')), isNull);
    expect(mineOf(shop(6, 'It', 'Stephen King')), isNull); // one short word and no writer: not sure enough
    await phone(t, Scaffold(body: Builder(builder: (c) => coverRow(c, [shop(1, 'A Game of Thrones', 'George R.R. Martin'), shop(5, 'A Clash of Kings', 'George R.R. Martin')]))));
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect((markOf(shop(1, 'A Game of Thrones', 'George R.R. Martin')).kind, markOf(shop(1, 'A Game of Thrones', 'George R.R. Martin')).phone), (MarkKind.mine, true));
    expect(markOf(shop(7, 'Dune: House Atreides', 'Brian Herbert')).kind, MarkKind.none);
    // Halfway: a ring with the percent.
    Store.setProgress(901, 0.42);
    refreshApp();
    await phone(t, Scaffold(body: Builder(builder: (c) => coverRow(c, [shop(1, 'A Game of Thrones', 'George R.R. Martin')]))));
    expect(find.text('42%'), findsOneWidget);
    expect(t.takeException(), isNull);
    // Finished and deleted, or read on paper: still known everywhere.
    Log.add(ReadBook('r1', 'Wool', 'Hugh Howey', dates: [1]));
    expect(markOf(shop(8, 'Wool (Silo Series, #1)', 'Hugh Howey')).kind, MarkKind.finished);
    expect(markOf(shop(8, 'Wool', 'Hugh Howey')).phone, isFalse);
    expect(markOf(shop(9, 'Wool', 'Somebody Else')).kind, MarkKind.none);
    // Something picked for a book is still coming in.
    Pick.note(const Pick('A Clash of Kings', 'George R.R. Martin', ''), 'torrents', 77);
    Coming.take(const [TbDownload('torrents', 77, 'x', 0.65, 1, 'downloading', false, '')]);
    expect((markOf(shop(5, 'A Clash of Kings', 'George R.R. Martin')).kind, markOf(shop(5, 'A Clash of Kings', 'George R.R. Martin')).part), (MarkKind.downloading, 0.65));
    Coming.take(const []);
    Store.setProgress(901, 1);
    refreshApp();
    await phone(t, Scaffold(body: Builder(builder: (c) => coverRow(c, [shop(1, 'A Game of Thrones', 'George R.R. Martin')]))));
    expect(find.byIcon(Icons.check), findsNothing);
    expect(find.byIcon(Icons.done_all), findsOneWidget);
    await done(t);
  });

  testWidgets('mini player hides when nothing is playing', (t) async {
    await prefs();
    await phone(t, const Scaffold(body: MiniPlayer()));
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    await done(t);
  });

  testWidgets('audiobooks: proper names, series sections and the options to fix them', (t) async {
    await prefs();
    const maas = 'Sarah J. Maas', acotar = 'A Court of Thorns and Roses';
    final now = DateTime.now().millisecondsSinceEpoch;
    void add(String id, String raw, String title, int n) {
      Store.addBook(Book(id, raw, 'In your TorBox'));
      Store.p.setInt('atried2_$id', now); // nothing here may use the network
      Store.nameBook(id, title, maas);
      Store.setOwnAudioSeries(id, n == 1 ? 'The A Court of Thorns and Roses Series' : acotar, n);
    }

    add('tbx:torrents:2', 'Sarah J. Maas - A Court of Mist and Fury (A Court of Thorns and', 'A Court of Mist and Fury', 2);
    add('tbx:torrents:1', 'ACOTAR 1', acotar, 1);
    Store.saveAudioProgress('tbx:torrents:2', 0, 6000);
    // Played again under its download name: the proper name and the place in it stay.
    Store.addBook(const Book('tbx:torrents:2', 'Sarah J. Maas - A Court of Mist and Fury (A Court of Thorns and', 'In your TorBox'));
    expect(Store.library().first.title, 'A Court of Mist and Fury');
    expect(Store.audioProgress('tbx:torrents:2')!.positionMs, 6000);
    // The ebook of the second one too, and what the catalogs list for the series.
    Store.addEbook(const Ebook(77, 'A Court of Mist and Fury', maas, '', 'local:x.html'));
    Store.setOwnSeries(77, acotar, 2);
    Stats.finish('atbx:torrents:1');
    SeriesLists.save(acotar, const [
      SeriesBook(Ebook(801, acotar, maas, '', 'ol:/works/1'), 2015, false, number: 1),
      SeriesBook(Ebook(802, 'A Court of Mist and Fury', maas, '', 'ol:/works/2'), 2016, false, number: 2),
      SeriesBook(Ebook(803, 'A Court of Wings and Ruin', maas, '', 'ol:/works/3'), 2017, false, number: 3),
      SeriesBook(Ebook(804, 'A Court of Frost and Starlight', maas, '', 'ol:/works/4'), 2018, false, number: 3.5),
    ]);
    final (shelves, rest) = shelvesOf(shelfWorks(0));
    expect((shelves.length, rest.length), (1, 0)); // one series, whichever way its name is written
    expect([for (final x in shelves.first.slots) (x.label, x.work?.both, x.finished)], [('#1', false, true), ('#2', true, false), ('#3', null, false), ('#3.5', null, false)]);
    expect(shelves.first.next?.title, 'A Court of Mist and Fury');
    expect(shelfWorks(1).length, 1);
    expect(shelfWorks(2).length, 2);

    await phone(t, const Scaffold(body: LibraryScreen()));
    expect(find.text('1 of 4 finished  ·  you have 2'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.text('Everything else'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Wings and Ruin, not in your library')), findsOneWidget);
    // A book you have both ways asks which.
    await t.tap(find.text('A Court of Mist and Fury').last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('Listen'), findsOneWidget);
    await t.tap(find.text('Select'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('1 picked'), findsOneWidget);
    await t.tap(find.text('All').last);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('2 picked'), findsOneWidget);
    await t.tap(find.text('Finished').last);
    await t.pump(const Duration(milliseconds: 300));
    expect(LibView.picked, isNull);
    expect(Stats.isFinished('e77') && Stats.isFinished('atbx:torrents:2'), isTrue);

    await phone(t, const ShelfPage(acotar));
    expect(find.text('NEXT TO GET'), findsOneWidget);
    await scrollAll(t);
    expect(find.textContaining('Not in your library', skipOffstage: false), findsWidgets);
    await phone(t, const FixPage());
    expect(find.text('Fix all automatically'), findsOneWidget);
    await scrollAll(t);
    // Filters: one plain list of what fits.
    LibView.status = 1;
    LibView.changed();
    await phone(t, const Scaffold(body: LibraryScreen()));
    expect(find.text('Nothing fits'), findsOneWidget);
    LibView.clear();
    late BuildContext c;
    await phone(t, Scaffold(body: Builder(builder: (x) {
      c = x;
      return const SizedBox();
    })));
    showLibraryView(c);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Series in rows'), findsOneWidget);
    Navigator.of(c).pop();
    await t.pump(const Duration(milliseconds: 500));
    bookMenu(c, Item.a(Store.library().first));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Fix name and cover', skipOffstage: false), findsOneWidget);
    expect(find.text('Set series', skipOffstage: false), findsOneWidget);
    await done(t);
  });

  testWidgets('books read: shelves, an open book, editing and adding', (t) async {
    await prefs();
    int ago(int d) => DateTime.now().subtract(Duration(days: d)).millisecondsSinceEpoch;
    for (var i = 1; i <= 12; i++) {
      Log.add(ReadBook('s$i', i == 3 ? 'The Extraordinarily Long and Winding Subtitle of a Book Nobody Remembers' : 'Volume $i', 'A. Writer',
          series: 'The Long Series', number: i.toDouble(), pages: i * 90, format: const ['ebook', 'audio', 'paper'][i % 3], own: true, dates: [ago(i * 20)], secs: i * 3000, days: {for (var d = 0; d < i * 3; d++) '2025-0${1 + d ~/ 28}-${(1 + d % 28).toString().padLeft(2, '0')}': 600 + d * 60}));
    }
    Log.add(ReadBook('one', 'Dune', 'Frank Herbert', own: true, dates: [0]));
    SeriesLists.save('The Long Series', [for (var i = 1; i <= 14; i++) SeriesBook(Ebook(600 + i, 'Volume $i', 'A. Writer', '', 'ol:/works/$i'), 2000 + i, false, number: i.toDouble())]);
    await phone(t, const BooksReadPage());
    expect(find.text('The Long Series'), findsOneWidget);
    expect(find.text('12 of 14 read'), findsOneWidget);
    await scrollAll(t);
    for (final s in ['Year', 'Author', 'Series']) {
      await t.drag(find.byType(ListView).first, const Offset(0, 5000));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text(s));
      await t.pump(const Duration(milliseconds: 300));
      expect(t.takeException(), isNull);
    }
    await t.tap(find.byTooltip('Show covers'));
    await t.pump(const Duration(milliseconds: 300));
    expect(t.takeException(), isNull);
    await t.tap(find.byTooltip('Show the shelves'));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.bySemanticsLabel(RegExp('^Volume 2 by')).first);
    await t.pump();
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 100)); // every step of the opening
    }
    expect(find.text('Your stats'), findsOneWidget);
    await t.tap(find.text('Turn the page'));
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Day by day'), findsOneWidget);
    expect(find.text('Your notes'), findsOneWidget);
    await t.tap(find.byTooltip('The next book'));
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Your stats'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('Rate 4 of 5'));
    await t.pump();
    expect(Log.all().where((b) => b.rating == 4).length, 1);
    await t.tap(find.byTooltip('Put it back'));
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Your stats'), findsNothing);
    // Typed in by hand: a title is needed, and everything typed is kept.
    await phone(t, Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => EditReadPage(draft: ReadBook('new', '', '', own: true)))), child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.text('Save'));
    await t.pump();
    expect(find.text('Give the book a title first'), findsOneWidget);
    await t.enterText(find.widgetWithText(TextField, 'Title'), 'Hatchet');
    await t.pump();
    await t.enterText(find.widgetWithText(TextField, 'Series'), 'Brian\u2019s Saga');
    await t.pump();
    await t.enterText(find.widgetWithText(TextField, 'Number'), '1');
    await t.pump();
    await t.enterText(find.widgetWithText(TextField, 'Pages'), '195');
    await t.pump();
    await t.enterText(find.widgetWithText(TextField, 'Hours'), '3,5');
    await t.pump();
    await t.tap(find.text('Save').first);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    final b = Log.all().firstWhere((x) => x.title == 'Hatchet');
    expect((b.series, b.number, b.pages, b.time, b.typed, Stats.readMs), ('Brian\u2019s Saga', 1.0, 195, 12600, true, 0));
    await phone(t, EditReadPage(book: b));
    await scrollAll(t);
    await phone(t, const AddReadPage());
    await phone(t, const YearPage());
    await scrollAll(t);
    await phone(t, const StatsScreen());
    await scrollAll(t);
    await phone(t, const BooksReadPage(), size: const Size(1024, 768));
    await phone(t, const Lite(on: true, child: BooksReadPage()));
    await done(t);
  });

  testWidgets('storage: tap a colour, tick things, see what goes', (t) async {
    await prefs();
    await t.runAsync(() async {
      Store.docs = Directory.systemTemp.createTempSync('stor').path;
      for (var i = 1; i <= 6; i++) {
        File(Store.path('imports/book$i/a.html'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(List.filled(200000 * i, 1));
        Store.addEbook(Ebook(i, 'An Ebook With Quite a Long Title, Volume $i', 'Some Author', '', '${i.isEven ? 'pdf' : 'local'}:imports/book$i/a.html'));
        Store.setOwnSeries(i, i < 4 ? 'A Series' : '', i);
      }
      File(Store.path('past/x.json'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List.filled(90000, 1));
    });
    Future<void> measured() async {
      for (var i = 0; i < 60; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    await phone(t, const StorageSettings());
    await measured();
    expect(find.text('used by Bad Wolf'), findsOneWidget);
    await t.tap(find.text('Comics and PDFs'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('used by Bad Wolf'), findsNothing);
    await t.ensureVisible(find.text('Clear cache'));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('Clear cache'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Free 90 KB'), findsOneWidget);
    await scrollAll(t);
    await t.tap(find.textContaining('Free 90 KB'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.text('Yes'));
    await t.pump();
    await measured();
    expect(Directory(Store.path('past')).existsSync(), isFalse);
    expect(Store.ebooks().length, 6);
    expect(t.takeException(), isNull);
    await done(t);
  });
}
