import 'package:bad_wolf/ui.dart';
import 'package:bad_wolf/bookshelf.dart';
import 'package:bad_wolf/readlog.dart';
import 'package:bad_wolf/stats.dart';
import 'package:bad_wolf/storage.dart';
import 'package:bad_wolf/covers.dart';
import 'package:bad_wolf/like.dart';
import 'package:bad_wolf/importer.dart';
import 'package:archive/archive.dart';
import 'dart:convert';
import 'dart:io';

import 'package:bad_wolf/catalog.dart';
import 'package:bad_wolf/comfort.dart';
import 'package:bad_wolf/data.dart';
import 'package:bad_wolf/library.dart';
import 'package:bad_wolf/packs.dart';
import 'package:bad_wolf/player.dart';
import 'package:bad_wolf/pdftoc.dart';
import 'package:bad_wolf/sources.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

var _n = 0;
CatBook book(String title, String author, {int year = 0, int ratings = 0, int editions = 0, String series = '', int pages = 0, bool apple = false}) =>
    CatBook(Ebook(++_n, title, author, '', '${apple ? 'apple' : 'ol'}:$_n'), year: year, ratings: ratings, editions: editions, series: series, pages: pages);

const addon = Addon('http://x/manifest.json', 'x', 'X', '', '', [], true, true, sources: true);
AddonSource copy(String name, {String kind = 'magnet', String hash = '', int? seeders, int? size, String indexer = 'Knaben'}) =>
    AddonSource(addon, 'Prowlarr · $indexer', kind, 'magnet:?xt=urn:btih:$hash', 'EPUB  ·  $name', const [], infoHash: hash, seeders: seeders, size: size);

void main() {
  group('PDF chapters', () {
    List<(String, int, int)> read(String f) => PdfToc.read(File('test/fixtures/$f.pdf').readAsBytesSync());
    const want = [('Part One – “Dawn”', 1, 1), ('Chapter 1', 2, 2), ('Chapter 2 (old\\new)', 2, 5), ('Part Two', 1, 8)];
    test('plain file', () => expect(read('classic'), want));
    test('compressed and linearized file', () => expect(read('packed'), want));
    test('named destinations', () => expect(read('named'), [('One', 1, 2), ('Two', 1, 7)]));
    test('no outline', () => expect(read('none'), isEmpty));
    test('encrypted', () => expect(read('locked'), isEmpty));
    test('pages going backwards are not trusted', () => expect(read('backwards'), isEmpty));
    test('not a PDF', () => expect(PdfToc.read(File('pubspec.yaml').readAsBytesSync()), isEmpty));
  });

  group('one entry per book', () {
    test('titles', () {
      expect(titleKey('Dungeon Crawler Carl: A LitRPG/Gamelit Adventure'), titleKey('Dungeon Crawler Carl'));
      expect(titleKey('Dune Messiah (Dune, #2)'), titleKey('Dune Messiah'));
      expect(titleKey("Dungeon Crawler Carl, Book 2: Carl's Doomsday Scenario"), titleKey('Carl’s Doomsday Scenario'));
      expect(titleKey('Dune: House Atreides'), isNot(titleKey('Dune')));
      expect(titleKey('Dune: House Atreides'), isNot(titleKey('Dune: House Harkonnen')));
      expect(titleKey('Wool 1'), isNot(titleKey('Wool 2')));
      expect(titleKey('It'), 'it');
    });
    test('authors', () {
      expect(sameWriter('J.K. Rowling', 'J. K. Rowling'), isTrue);
      expect(sameWriter('Matt Dinniman', 'Matthew Dinniman'), isTrue);
      expect(sameWriter('Brian Herbert', 'Brian Herbert & Kevin J. Anderson'), isTrue);
      expect(sameWriter('Frank Herbert', 'Brian Herbert'), isFalse);
    });
    test('merging keeps the best of both', () {
      final l = <CatBook>[];
      addTo(l, book('Dune', 'Frank Herbert', year: 1965, pages: 604, editions: 120));
      addTo(l, book('Dune', 'Frank Herbert', ratings: 9000, apple: true));
      addTo(l, book('Dune: House Atreides', 'Brian Herbert', year: 1999));
      expect(l.length, 2);
      expect((l.first.year, l.first.pages, l.first.ratings), (1965, 604, 9000));
      expect(l.first.e.url, startsWith('apple:'));
    });
  });

  test('results: the book, its series in order, box sets, others, then guides', () {
    final all = [
      book('Dune Study Guide', 'BookCaps', editions: 9),
      book('Dune: House Atreides', 'Brian Herbert', year: 1999, editions: 20),
      book('Children of Dune', 'Frank Herbert', year: 1976, editions: 60, series: 'Dune Chronicles'),
      book('Dune, Dune Messiah, Children of Dune', 'Frank Herbert', editions: 4),
      book('Dune Messiah', 'Frank Herbert', year: 1969, editions: 70, series: 'Dune Chronicles'),
      book('Dune', 'Frank Herbert', year: 1965, editions: 120, series: 'Dune Chronicles'),
      book('Gardening for All', 'Someone Else'),
    ];
    expect([for (final b in orderBooks(all, 'dune')) b.title],
        ['Dune', 'Dune Messiah', 'Children of Dune', 'Dune, Dune Messiah, Children of Dune', 'Dune: House Atreides', 'Dune Study Guide']);
  });

  test('only the picked book: packs and other books are kept apart', () {
    const f = 'Frank Herbert';
    CopyFit dune(String n) => fitOf('Dune', f, n);
    for (final n in ['Dune by Frank Herbert EPUB', 'Frank Herbert - Dune (Unabridged) M4B', 'Dune - Frank Herbert (1965) [Retail]', 'Dune (Audiobook)(Fiction)',
      'Dune.Frank.Herbert.EPUB', 'Frank Herbert - Dune read by Scott Brick', 'Dune Complete Unabridged Frank Herbert MP3']) {
      expect(dune(n), CopyFit.exact, reason: n);
    }
    for (final n in ['Dune Volumes 1 - 6 - Frank Herbert', 'Prelude to Dune complete series by Frank Herbert [EPUB, AZW3]', 'Dune Trilogy Frank Herbert', 'Frank Herbert 6 books']) {
      expect(dune(n), CopyFit.pack, reason: n);
    }
    for (final n in ['Dune Messiah by Frank Herbert EPUB', 'CHAPTERHOUSE: DUNE — FRANK HERBERT', 'Dune House Atreides Brian Herbert', 'Frank Herbert-Dune Der Wuestenplanet']) {
      expect(dune(n), CopyFit.other, reason: n);
    }
    const m = 'Matt Dinniman';
    expect(fitOf('Dungeon Crawler Carl', m, 'Dungeon Crawler Carl (Dungeon Crawler Carl 01) by Matt Dinniman (Audiobook)(Fiction)'), CopyFit.exact);
    expect(fitOf('Carl’s Doomsday Scenario', m, "Dungeon Crawler Carl 02 - Carl's Doomsday Scenario"), CopyFit.exact);
    expect(fitOf("Carl's Doomsday Scenario", m, 'Matt Dinniman - Dungeon Crawler Carl 02 - Carl_s Doomsday Scenario M4B'), CopyFit.exact);
    expect(fitOf('The Gate of the Feral Gods', m, 'The Gate of the Feral Gods: Dungeon Crawler Carl, Book 4'), isNot(CopyFit.pack));
    expect(fitOf('The Midnight Library', 'Matt Haig', 'Midnight Library The Matt Haig'), CopyFit.exact);
    expect(fitOf('The Midnight Library', 'Matt Haig', 'The.Midnight.Library.by.Matt.Haig'), CopyFit.exact);
    expect(fitOf('The Complete Sherlock Holmes', 'Arthur Conan Doyle', 'The Complete Sherlock Holmes - Arthur Conan Doyle EPUB'), CopyFit.exact);
  });

  test('names with the series, a part number or a cut-off ending', () {
    const m = 'A Court of Mist and Fury', a = 'Sarah J. Maas', s = 'A Court of Thorns and Roses';
    for (final n in [
      'Sarah J. Maas - A Court of Mist and Fury (A Court of Thorns and',
      'A.Court.of.Mist.and.Fury.Part.1-2.by.Sarah.J.Maas',
      'A Court of Mist and Fury: A Court of Thorns and Roses, Book 2 (Graphic Audio) - Sarah J. M',
      'Sarah J Maas  A Court of Mist and Fury  Part 1 (A Court of Thorns and Roses  2)',
      'Maas, Sarah J - A Court of Thorns and Roses 02 - A Court of Mist and Fury',
    ]) {
      expect(fitOf(m, a, n, series: s), CopyFit.exact, reason: n);
    }
    for (final n in ['Challenge Form for A Court of Mist and Fury by Sarah J. Maas', 'A Court of Thorns and Roses by Sarah J Maas EPUB', 'Sarah J Maas  A Court of Wings and Ruin  Part 3 (A Court of Thorns and Roses  3)']) {
      expect(fitOf(m, a, n, series: s), CopyFit.other, reason: n);
    }
    expect(fitOf(s, a, 'Maas, Sarah J - A Court of Thorns and Roses 02 - A Court of Mist and Fury', series: s), CopyFit.other);
    expect(fitOf('Dune', 'Frank Herbert', 'Dune Messiah by Frank Herbert EPUB', series: 'Dune'), CopyFit.other);
    expect(fitOf('Henry IV, Part 1', 'William Shakespeare', 'Henry IV Part 1 - William Shakespeare EPUB'), CopyFit.exact);
    expect(fitOf('Henry IV, Part 1', 'William Shakespeare', 'Henry IV Part 2 - William Shakespeare EPUB'), isNot(CopyFit.exact));
    expect([for (final n in ['X Part 1 M4B', 'X.Part.1-2', 'X Part 2 of 2', 'X', 'Party 5']) partOf(n)], ['Part 1', '', 'Part 2', '', '']);
  });

  test('which book an audiobook download is', () {
    const maas = 'Sarah J. Maas';
    final hits = [
      const Ebook(1, 'A Court of Thorns and Roses', maas, 'c1', ''),
      const Ebook(2, 'A Court of Mist and Fury (Part 1 of 2) (Dramatized Adaptation): A Court of Thorns and Roses, Book 2', maas, 'c2', ''),
      const Ebook(3, 'A Court of Mist and Fury: A Court of Thorns and Roses, Book 2', maas, 'c3', ''),
      const Ebook(4, 'Summary of A Court of Mist and Fury', 'Someone Else', 'c4', ''),
      const Ebook(5, 'Dune', 'Frank Herbert', 'd1', ''),
      const Ebook(6, "Carl's Doomsday Scenario: Dungeon Crawler Carl, Book 2", 'Matt Dinniman', 'x2', ''),
      const Ebook(7, 'Dungeon Crawler Carl', 'Matt Dinniman', 'x1', ''),
    ];
    String? m(String n, [String a = 'In your TorBox']) => matchAudio(n, a, hits)?.cover;
    for (final n in [
      'Sarah J. Maas - A Court of Mist and Fury (A Court of Thorns and',
      'A.Court.of.Mist.and.Fury.Part.1-2.by.Sarah.J.Maas',
      'A Court of Mist and Fury',
      'A Court of Mist and Fury (Unabridged) [MP3 64kbps]',
      'Maas, Sarah J - A Court of Thorns and Roses 02 - A Court of Mist and Fury',
      'Sarah J Maas - ACOTAR 02 - A Court of Mist and Fury',
      'A Court of Mist and Fury - Sarah J. Maas - Jennifer Ikeda',
    ]) {
      expect(m(n), 'c3', reason: n);
    }
    expect(matchAudio('Sarah J. Maas - A Court of Mist and Fury (A Court of Thorns and', '', hits)?.title, 'A Court of Mist and Fury');
    expect(m('Sarah J. Maas - A Court of Thorns and Roses (A Court of Thorns a'), 'c1');
    expect(m('Dungeon Crawler Carl 02 - Carl_s Doomsday Scenario'), isNot('x1'));
    expect(m("Dungeon Crawler Carl 02 - Carl's Doomsday Scenario"), 'x2');
    expect(m('Matt Dinniman - Dungeon Crawler Carl'), 'x1');
    for (final n in ['Frank Herbert - Dune - Dune Messiah', 'Dune Messiah', 'Sarah J. Maas - Dwor Mgiel i Furii [PL] eds [MP3@128]', 'Sarah.J.Maas-A.Court.of.Splintered.Harmony', '']) {
      expect(m(n), isNull, reason: n);
    }
    expect(m('Dune', 'Brian Aldiss'), isNull);
    expect(seriesKey('The Dune Series'), seriesKey('Dune'));
    expect(messyAudioName('A Court of Mist and Fury'), isFalse);
    expect(messyAudioName('Sarah J. Maas - A Court of Mist and Fury (A Court of Thorns and'), isTrue);
  });

  test('night hours and when the battery saver starts', () {
    expect([for (final h in [20, 21, 23, 0, 6, 7, 12]) Comfort.inHours(h * 60, 21 * 60, 7 * 60)], [false, true, true, true, true, false, false]);
    expect([for (final h in [8, 9, 16, 17]) Comfort.inHours(h * 60, 9 * 60, 17 * 60)], [false, true, true, false]);
    bool save(int level, {bool low = false, bool charging = false}) => Power.shouldSave(level: level, lowPower: low, charging: charging, below: 20);
    expect([save(20), save(21), save(10, charging: true), save(80, low: true), save(-1)], [true, false, false, true, false]);
    expect(warmTint(0), [1, 1, 1]);
    expect(warmTint(1)[2], lessThan(0.2));
  });

  test('numbers for a series that came without any', () {
    SeriesBook b(String t, int y, [double? n]) => SeriesBook(Ebook(y, t, 'Veronica Roth', '', 'ol:$y'), y, false, number: n);
    List<double?> n(List<SeriesBook> l, [Map<String, int> h = const {}]) => [for (final x in numberBooks(l, h)) x.number];
    final d = [b('Divergent', 2011), b('Insurgent', 2012), b('Allegiant', 2013)];
    expect(n(d), [1, 2, 3]);
    expect(n(d, {Series.posKey('Insurgent'): 2}), [1, 2, 3]);
    expect(n(d, {Series.posKey('Insurgent'): 3}), [null, 3, null]); // the listing disagrees: only what it says
    expect(n([b('A', 2011), b('B', 2011)]), [null, null]);
    expect(n([...d, b('Four: A Divergent Collection', 2014)]), [null, null, null, null]);
    expect(n([b('A', 2011, 1), b('B', 2012)]), [1, null]);
  });

  test('a book joins the series that is missing it', () async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    const rr = 'Rick Riordan', pj = 'Percy Jackson & the Olympians', full = 'Percy Jackson and the Olympians: The Chalice of the Gods';
    expect(seriesKey(pj), seriesKey('Percy Jackson and the Olympians'));
    expect(bookKey(full, pj), bookKey('The Chalice of the Gods', pj));
    expect(bookKey('Divergent', 'Divergent'), Series.posKey('Divergent'));
    SeriesBook b(int i, String t, double n) => SeriesBook(Ebook(900 + i, t, rr, '', 'ol:$i'), 2004 + i, false, number: n);
    SeriesLists.save(pj, [b(1, 'The Lightning Thief', 1), b(2, 'The Sea of Monsters', 2), b(6, 'The Chalice of the Gods', 6)]);
    for (final (i, t) in ['The Lightning Thief', 'The Sea of Monsters'].indexed) {
      Store.addEbook(Ebook(i + 1, t, rr, '', 'local:$i'));
      Store.setOwnSeries(i + 1, pj, i + 1);
    }
    List<(String, bool)> slots() => [for (final x in shelvesOf(shelfWorks(0)).$1.firstWhere((s) => s.works.length > 1).slots) (x.label, x.work != null)];
    expect(slots(), [('#1', true), ('#2', true), ('#6', false)]);
    // Added before, under the file's own name and no series; then under some other series name.
    Store.addEbook(const Ebook(3, full, rr, '', 'local:3'));
    expect(slots(), [('#1', true), ('#2', true), ('#6', true)]);
    Store.setOwnSeries(3, 'Camp Half-Blood Chronicles', null);
    expect(slots(), [('#1', true), ('#2', true), ('#6', true)]);
    expect(shelvesOf(shelfWorks(0)).$1.length, 1);
    Store.updateEbook(const Ebook(3, full, 'Someone Else', '', 'local:3'));
    expect(slots().last, ('#6', false));
    // Picked from the + now: it takes the book's name, series and number.
    Pick.note(const Pick('The Chalice of the Gods', rr, 'c', series: pj, number: 6), 'torrents', 44);
    final got = Pick.of('torrents', 44)!.use(const Ebook(4, 'rr_pjo6_retail', 'Riordan, R', '', 'local:4'));
    expect((got.title, got.author, got.cover, Store.ownSeries(4)), ('The Chalice of the Gods', rr, 'c', (pj, 6)));
    Pick.note(null, 'torrents', 44);
    expect(Pick.of('torrents', 44), isNull);
  });

  test('a graphic novel is not the novel', () {
    AppleBooks.about['apple:9001'] = 'The bestselling novel, now a stunning graphic novel adapted and illustrated by Fred Fordham.';
    final l = <CatBook>[];
    addTo(l, CatBook(const Ebook(1, 'The Midnight Library', 'Matt Haig & Fred Fordham', 'g', 'apple:9001')));
    addTo(l, CatBook(const Ebook(2, 'The Midnight Library', 'Matt Haig', 'n', 'ol:/works/OL9W'), year: 2019, pages: 304, editions: 40));
    expect([for (final b in orderBooks(l, 'the midnight library')) (b.author, b.kind, b.pages)], [('Matt Haig', '', 304), ('Matt Haig & Fred Fordham', 'Graphic novel', 0)]);
    // Without a word about it, the plain entry still keeps its own cover and author.
    final m = <CatBook>[];
    addTo(m, CatBook(const Ebook(2, 'The Midnight Library', 'Matt Haig', 'n', 'ol:/works/OL9W')));
    addTo(m, CatBook(const Ebook(3, 'The Midnight Library', 'Matt Haig & Fred Fordham', 'g', 'apple:9002')));
    expect((m.length, m.first.e.cover), (1, 'n'));
  });

  test('books credited to two people', () {
    expect(mainAuthor('Max Brallier & Douglas Holgate'), 'Max Brallier');
    expect(mainAuthor('Max Brallier, Douglas Holgate'), 'Max Brallier');
    expect(mainAuthor('Herbert, Frank'), 'Herbert, Frank');
    expect(mainAuthor('Andy Weir'), 'Andy Weir');
    const w = 'Max Brallier & Douglas Holgate';
    const z = 'The Last Kids on Earth and the Zombie Parade';
    expect(fitOf(z, w, 'The Last Kids on Earth .. the Zombie Parade by Max Brallier EPUB'), CopyFit.exact);
    expect(fitOf('The Last Kids on Earth and the Skeleton Road', w, 'The Last Kids on Earth and the Skeleton Road by M. Brallier EPUB'), CopyFit.exact);
    expect(fitOf('The Last Kids on Earth', w, 'The Last Kids on Earth .. the Zombie Parade by Max Brallier EPUB'), CopyFit.other);
    final l = [
      book('The Last Kids on Earth', w, year: 2015, pages: 816),
      book(z, w, year: 2016, pages: 300),
      book('The Last Kids on Earth and the Nightmare King', 'Max Brallier', year: 2017, pages: 272),
      book('The Last Kids on Earth and the Cosmic Beyond', w, year: 2018, pages: 288),
      book('Something Else Entirely', w),
    ];
    nameFamilies(l);
    expect([for (final b in l) b.series], [for (var i = 0; i < 4; i++) 'The Last Kids on Earth', '']);
    expect([for (final b in l) b.pages], [0, 300, 272, 288, 0]);
    expect(l.every((b) => b.number == null), isTrue);
  });

  test('authors: whoever wrote the top book, then name matches', () {
    final l = [book('Dune', 'Frank Herbert'), book('Dune Messiah', 'Frank Herbert'), book('Dune: House Atreides', 'Brian Herbert'), book('Dune: House Harkonnen', 'Brian Herbert'), book('Dune Buggies', 'Bob Smith')];
    expect([for (final a in orderAuthors('dune', l, [CatAuthor('Kyra Dune', works: 39)])) a.name], ['Frank Herbert', 'Brian Herbert', 'Kyra Dune']);
    expect(orderAuthors('matt haig', [book('A Life of Matt Haig', 'Someone'), book('The Humans', 'Matt Haig')], [CatAuthor('Matt Haig', works: 60)]).first.name, 'Matt Haig');
  });

  test('formats come from the files inside', () {
    expect(formatsIn(['Dune/Dune.azw3', 'Dune/Dune.epub', 'readme.txt']), ['EPUB', 'Kindle']);
    expect(formatsIn(['a.part01.rar']), isEmpty);
    TorBox.filesOf['d' * 40] = ['Dune.epub'];
  });

  test('copies that are the same thing are one entry', () {
    final (good, _) = rankWith([
      copy('The Midnight Library by Matt Haig EPUB', hash: '1' * 40, seeders: 57, size: 1200000),
      copy('The Midnight Library by Matt Haig EPUB', hash: '2' * 40, seeders: 20, size: 1210000),
      copy('The Midnight Library by Matt Haig EPUB', hash: '3' * 40, seeders: 20, size: 9000000),
    ], const {}, const {});
    expect([for (final g in groupCopies(good)) g.length], [2, 1]);
  });

  test('narrator and abridged only when the name says so', () {
    expect(narratorOf('Dune (Unabridged) Read by Scott Brick M4B'), 'Scott Brick');
    expect(narratorOf('Dungeon Crawler Carl narrated by Jeff Hays'), 'Jeff Hays');
    expect(narratorOf('Dune by Frank Herbert EPUB'), '');
    expect(abridgedOf('Dune Unabridged'), 'Unabridged');
    expect(abridgedOf('Dune (Abridged)'), 'Abridged');
    expect(abridgedOf('Dune'), '');
  });

  test('copies: same torrent from two places is one copy, cached first', () {
    final a = 'a' * 40, b = 'b' * 40;
    final (good, slow) = rankWith([
      copy('Dune by Frank Herbert EPUB', hash: a, seeders: 40),
      copy('Dune by Frank Herbert EPUB', hash: a, seeders: 40, indexer: 'TorrentCSV'),
      copy('Dune retail EPUB', hash: b, seeders: 2),
      copy('Dune old EPUB', hash: 'c' * 40, seeders: 1),
    ], {b}, const {});
    expect(good.first.src.infoHash, b);
    expect(good[1].from, ['Knaben', 'TorrentCSV']);
    expect(slow.length, 1);
    expect(good[1].src.release, 'Dune by Frank Herbert EPUB');
    expect(copyLink(good[1].src), startsWith('magnet:?xt=urn:btih:$a'));
  });

  test('language, edition and recording come from the name or the source, never a guess', () {
    expect(languageOf('Dune by Frank Herbert EPUB'), '');
    expect(languageOf('Dune by Frank Herbert EPUB', given: 'English'), 'English');
    expect(languageOf('Sarah J. Maas - Dwor Mgiel i Furii [PL]'), 'Polish');
    expect(languageOf('Der Wüstenplanet German EPUB'), 'German');
    expect(languageOf('The Spanish Love Deception - Elena Armas EPUB', known: 'The Spanish Love Deception Elena Armas'), '');
    expect(languageOf('It by Stephen King (1986)', known: 'It Stephen King'), '');
    expect(editionOf('Dune (Illustrated Deluxe Edition)', 'Dune'), 'Illustrated');
    expect(editionOf('Fury 10th Anniversary Recording', 'Fury'), '10th anniversary');
    expect(recordingOf('A Court of Mist and Fury (Graphic Audio)'), 'Dramatized');
    expect(recordingOf('A Court of Mist and Fury (10th Anniversary Recording).m4b'), 'Anniversary');
    expect(recordingOf('A Court of Mist and Fury'), 'Regular');
  });

  test('what is inside a pack', () {
    final l = booksInside(['x/Dune.epub', 'x/Dune.mobi', 'x/Dune Messiah.epub', 'x/cover.jpg']);
    expect(l.length, 2);
    expect(insidePack('Dune Messiah', 'Frank Herbert', l), 'Dune Messiah');
    expect(insidePack('Children of Dune', 'Frank Herbert', l), isNull);
    expect(booksInside(['P/01 - Wool/a.mp3', 'P/01 - Wool/b.mp3', 'P/02 - Shift/a.mp3']).length, 2);
  });

  test('a file that says it is another book', () {
    const p = Pick('A Court of Mist and Fury', 'Sarah J. Maas', '', series: 'A Court of Thorns and Roses');
    expect(wrongBook('A Court of Wings and Ruin', 'Sarah J. Maas', p), isTrue);
    expect(wrongBook('A Court of Mist and Fury', 'Sarah J. Maas', p), isFalse);
    expect(wrongBook('Unknown', '', p), isFalse);
    expect(wrongBook('acomaf_retail.epub', 'x', p), isFalse);
  });

  test('links', () {
    expect(linkKind('dune messiah'), isNull);
    expect(linkKind('magnet:?xt=urn:btih:abc&dn=Dune'), 'magnet');
    expect(linkKind('https://x.org/a.torrent'), 'torrent');
    expect(linkKind('https://x.org/a.nzb?key=1'), 'nzb');
    expect(linkKind('https://x.org/a.epub'), 'file');
  });

  test('books named after their place in a series: The Expanse', () async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    const by = 'James S. A. Corey';
    expect(numberedName('Expanse 02.5 - Gods of Risk'), ('Expanse', 2.5, 'Gods of Risk'));
    expect(numberedName("James S. A. Corey - Expanse 02 - Caliban's War"), ('Expanse', 2.0, "Caliban's War"));
    expect(numberedName('Nineteen Eighty-Four'), isNull);
    final l = [
      const Ebook(1, 'Expanse 0.1 - Drive', by, '', 'local:a'),
      const Ebook(2, 'Expanse 02 - Caliban\'s War', by, '', 'local:b'),
      const Ebook(3, 'Expanse 02.5 - Gods of Risk', by, '', 'local:c'),
      const Ebook(4, 'The Butcher of Anderson Station: An Expanse Short Story', by, '', 'local:d'),
      const Ebook(5, '1984', 'George Orwell', '', 'local:e'),
      const Ebook(6, 'Catch 22 - A Novel', 'Joseph Heller', '', 'local:f'),
      const Ebook(7, 'Expanse 01 - Leviathan Wakes', by, '', 'local:g'),
    ];
    l.forEach(Store.addEbook);
    expect(fixNumbered(), isTrue);
    expect(fixNumbered(), isFalse);
    Ebook at(int id) => Store.ebooks().firstWhere((e) => e.id == id);
    expect(at(3).title, 'Gods of Risk');
    expect(Store.ownNumber(3), 2.5);
    expect(at(6).title, 'Catch 22 - A Novel');
    final (shelves, rest) = shelvesOf(shelfWorks(1));
    expect(shelves.single.name, 'Expanse');
    expect([for (final s in shelves.single.slots) '${s.label} ${s.title}'.trim()],
        ['#0.1 Drive', '#1 Leviathan Wakes', "#2 Caliban's War", '#2.5 Gods of Risk', 'The Butcher of Anderson Station: An Expanse Short Story']);
    expect(rest.map((w) => w.title), unorderedEquals(['1984', 'Catch 22 - A Novel']));
    // Changing the name of the series keeps 2.5.
    Store.setOwnSeries(3, 'The Expanse', Store.ownSeries(3)?.$2);
    expect(Store.ownNumber(3), 2.5);
  });

  test('two books that start alike are not the same book', () {
    Ebook e(String t) => Ebook(t.hashCode, t, 'James S. A. Corey', '', 'local:x');
    expect(sameEdition(e('The Expanse: Drive'), e('The Expanse: The Churn')), isFalse);
    expect(sameEdition(e('Expanse 1'), e('Expanse 2')), isFalse);
    expect(sameEdition(e('Leviathan Wakes'), e('Leviathan Wakes: Book One of The Expanse')), isTrue);
  });

  test('an EPUB with mistakes in it still opens', () async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    Store.docs = Directory.systemTemp.createTempSync('epub').path;
    Future<Ebook> make(String opf, {String chapter = '<html><body><p>Hello</p><img src="100%.jpg"/></body></html>'}) {
      final z = Archive();
      void add(String n, String t) => z.addFile(ArchiveFile(n, utf8.encode(t).length, utf8.encode(t)));
      add('META-INF/container.xml', '<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>');
      add('OEBPS/content.opf', opf);
      add('OEBPS/Ch 1.xhtml', chapter);
      return Importer.importBytes(ZipEncoder().encode(z)!, 'Expanse 07 - Persepolis Rising.epub');
    }

    const rest = '<manifest><item id="a" href="ch%201.xhtml"/><item id="b" href="50%off.png"/></manifest><spine><itemref idref="a"/></spine></package>';
    // A bare % in a link, wrong capitals in a file name.
    var e = await make('<package><metadata><title>Persepolis Rising</title><creator>James S. A. Corey</creator></metadata>$rest');
    expect((e.title, e.author), ('Persepolis Rising', 'James S. A. Corey'));
    expect(File(Store.path(e.url.substring(6))).readAsStringSync(), contains('Hello'));
    // A bare & and a web page code.
    e = await make('<package><metadata><title>Persepolis Rising</title><publisher>Orbit & Co&nbsp;</publisher></metadata>$rest');
    expect(e.title, 'Persepolis Rising');
    // A tag that is never closed.
    e = await make('<package><metadata><title>Persepolis Rising</title><description><p>Oops</description></metadata>$rest');
    expect(e.title, 'Persepolis Rising');
    // Nothing readable at all is still an error.
    expect(make('<package><metadata/><manifest/><spine><itemref idref="zz"/></spine></package>'), throwsException);
  });

  test('titles and authors inside a series are tidied', () async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    for (final (id, t, a) in [(1, 'Strange Dogs (Expanse)', 'James S. A. Corey'), (2, 'Gods of Risk', 'Corey, James S.A.'), (3, 'Drive (short)', 'James S. A. Corey')]) {
      Store.addEbook(Ebook(id, t, a, '', 'local:$id'));
      Store.setOwnSeries(id, 'The Expanse', id);
    }
    expect(fixNumbered(), isTrue);
    Ebook at(int id) => Store.ebooks().firstWhere((e) => e.id == id);
    expect(at(1).title, 'Strange Dogs');
    expect(at(2).author, 'James S. A. Corey');
    expect(at(3).title, 'Drive (short)');
  });

  test('more like this leaves out what you have and what does not fit', () async {
    CatBook b(int i, String t, String a, [String s = '']) => CatBook(Ebook(i, t, a, '', 'ol:$i'), series: s);
    expect(tellingSubjects(['Fiction', 'Space warfare', 'nyt:x=1', 'space warfare', 'Accessible book', 'Interplanetary voyages']), ['Space warfare', 'Interplanetary voyages']);
    final found = [
      b(1, 'Leviathan Wakes', 'James S. A. Corey', 'The Expanse'), b(2, 'Red Rising', 'Pierce Brown', 'Red Rising Saga'), b(3, 'Golden Son', 'Pierce Brown', 'Red Rising Saga'), //
      b(4, 'The Martian', 'Andy Weir'), b(5, 'Dune Study Guide', 'Somebody'), b(6, 'Artemis', 'Andy Weir'), b(7, 'Project Hail Mary', 'Andy Weir'),
    ];
    var a = await sortAlike(found, title: "Caliban's War", series: 'The Expanse');
    expect([for (final s in a.series) s.name], ['Red Rising Saga']);
    expect([for (final x in a.books) x.title], ['The Martian', 'Artemis']);
    a = await sortAlike(found, title: "Caliban's War", series: 'The Expanse', audio: (x) async => x.title == 'Artemis' ? x.e : null);
    expect((a.series.length, a.books.single.title), (0, 'Artemis'));
  });

  test('covers are kept on the phone, and a site that is down is replaced', () async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    Store.docs = Directory.systemTemp.createTempSync('cov').path;
    expect(CoverFiles.isPicture(List.filled(43, 0x47)), isFalse);
    final jpg = [0xFF, 0xD8, 0xFF, ...List.filled(600, 1)];
    expect(CoverFiles.isPicture(jpg), isTrue);
    var asked = 0;
    final srv = await HttpServer.bind('127.0.0.1', 0);
    srv.listen((r) {
      asked++;
      r.response.add(jpg);
      r.response.close();
    });
    await HttpOverrides.runZoned(() async {
      final u = 'http://127.0.0.1:${srv.port}/a.jpg';
      expect(CoverFiles.have(u), isNull);
      final f = await CoverFiles.get(u);
      expect(f!.existsSync(), isTrue);
      expect((await CoverFiles.get(u))!.path, f.path);
      expect(asked, 1);
    }, createHttpClient: null);
    await srv.close(force: true);
  });

  test('answers are kept', () async {
    Store.docs = Directory.systemTemp.createTempSync('kept').path;
    expect(Kept.read('a'), isNull);
    const info = SeriesInfo('Silo', [SeriesBook(Ebook(1, 'Wool', 'Hugh Howey', '', 'ol:1'), 2011, true, number: 1), SeriesBook(Ebook(2, 'In the Air', 'Hugh Howey', '', 'ol:2'), 2012, false, number: 1.5)]);
    await Kept.write('a', info.toJson());
    final back = SeriesInfo.fromJson(Kept.read('a')!.$1 as Map);
    expect((back.name, back.books.length, back.books[1].number, back.books[0].current), ('Silo', 2, 1.5, true));
    expect(Kept.read('a', days: 0)!.$2, isFalse);
  });

  test('a book you have shows your own cover everywhere', () async {
    SharedPreferences.setMockInitialValues({});
    Store.p = await SharedPreferences.getInstance();
    Store.addEbook(const Ebook(1, 'Leviathan Wakes', 'James S. A. Corey', 'file:x.jpg', 'local:a'));
    appChanged.value++;
    expect(ownCover('Leviathan Wakes', 'James S. A. Corey', 'http://slow'), 'file:x.jpg');
    expect(ownCover("Caliban's War", 'James S. A. Corey', 'http://slow'), 'http://slow');
  });

  group('books read', () {
    Future<void> fresh([Map<String, Object> old = const {}]) async {
      SharedPreferences.setMockInitialValues(old);
      Store.p = await SharedPreferences.getInstance();
      Store.docs = Directory.systemTemp.createTempSync('read').path;
      Stats.init();
    }

    test('deleting a finished book keeps it, its cover and every stat', () async {
      await fresh();
      final dir = Directory(Store.path('imports/book5'))..createSync(recursive: true);
      File('${dir.path}/cover.png').writeAsBytesSync(List.filled(900, 7));
      const e = Ebook(5, 'Leviathan Wakes', 'James S. A. Corey', 'file:imports/book5/cover.png', 'local:imports/book5/x.html');
      Store.addEbook(e);
      Store.setOwnSeries(5, 'The Expanse', 1);
      for (var i = 0; i < 20; i++) {
        Stats.addReading(const Duration(seconds: 90), 5);
      }
      Store.setProgress(5, 1);
      Store.setProgress(5, 1);
      expect((Stats.finished, Stats.finishedThisYear, Stats.finishedAs('ebook'), Stats.favoriteAuthor()), (1, 1, 1, 'James S. A. Corey'));
      Store.removeEbook(e);
      expect(dir.existsSync(), isFalse);
      expect((Stats.finished, Stats.finishedThisYear, Stats.favoriteAuthor()), (1, 1, 'James S. A. Corey'));
      final b = Log.all().single;
      expect((b.title, b.series, b.number, b.time, b.took, b.dates.length), ('Leviathan Wakes', 'The Expanse', 1.0, 1800, 1, 1));
      expect(File(Store.path(b.cover.substring(5))).existsSync(), isTrue);
      Stats.reset();
      expect((Log.all().single.time, Stats.finished), (1800, 1));
      // It survives being written down and read back.
      final again = ReadBook.fromJson(jsonDecode(jsonEncode(b.toJson())) as Map);
      expect((again.title, again.number, again.time, again.keys.single, again.byDay.length), (b.title, 1.0, 1800, 'e5', 1));
    });

    test('one book, one spine; reading it again adds a date', () async {
      await fresh();
      Store.addEbook(const Ebook(1, 'Dune', 'Frank Herbert', '', 'local:a'));
      Store.addBook(const Book('tbx:torrents:9', 'Dune', 'Frank Herbert'));
      Stats.finish('e1');
      Stats.finish('atbx:torrents:9');
      expect((Log.all().length, Log.all().single.dates.length, Log.all().single.keys.length), (1, 1, 2));
      final b = Log.all().single;
      b.dates = [DateTime(2024, 5, 1).millisecondsSinceEpoch];
      Log.save();
      Store.setProgress(1, 1); // still open on its last page: nothing new
      expect(b.dates.length, 1);
      Stats.startOver('e1');
      Store.setProgress(1, 0);
      Store.setProgress(1, 1);
      expect(Log.all().single.dates.length, 2);
      expect((Stats.finishedIn(2024), Stats.finishedThisYear), (1, 1));
      // Another number is another book, and so is another title.
      expect(Log.same(ReadBook('x', 'Dune', 'Frank Herbert', number: 1), 'Dune', 'Frank Herbert', 2), isFalse);
      expect(Log.same(ReadBook('x', 'Dune', 'Frank Herbert'), 'Dune Messiah', 'Frank Herbert', null), isFalse);
      // Marked as unread it goes, unless you wrote something on it.
      Store.addEbook(const Ebook(2, 'Emma', 'Jane Austen', '', 'local:b'));
      Stats.finish('e2');
      Log.unread('e2');
      expect(Log.all().length, 1);
      b.note = 'Loved it';
      Log.unread('e1');
      Log.unread('atbx:torrents:9');
      expect(Log.all().single.note, 'Loved it');
    });

    test('the shelf starts with what was finished before it existed', () async {
      await fresh({
        'ebooks': jsonEncode([const Ebook(3, 'Emma', 'Jane Austen', '', 'local:b').toJson()]),
        'st_done': jsonEncode({'e3': 0, 'e4': 1700000000000}),
      });
      expect((Log.all().single.title, Log.all().single.year, Log.lost), ('Emma', 0, 1));
      Stats.init();
      expect((Log.all().length, Log.lost), (1, 1));
    });

    test('a book read on paper counts in its series', () async {
      await fresh();
      Log.add(ReadBook('r1', 'The Expanse: Leviathan Wakes', 'James S. A. Corey', series: 'The Expanse', number: 1, pages: 577, own: true, dates: [DateTime(2020, 2, 3).millisecondsSinceEpoch]));
      expect(Log.has('Leviathan Wakes', 'James S.A. Corey', 'The Expanse'), isTrue);
      expect(Log.has("Caliban's War", 'James S. A. Corey', 'The Expanse'), isFalse);
      SeriesLists.save('The Expanse', const [
        SeriesBook(Ebook(11, 'Leviathan Wakes', 'James S. A. Corey', '', 'ol:1'), 2011, false, number: 1),
        SeriesBook(Ebook(12, "Caliban's War", 'James S. A. Corey', '', 'ol:2'), 2012, false, number: 2),
      ]);
      Store.addEbook(const Ebook(12, "Caliban's War", 'James S. A. Corey', '', 'local:c'));
      Store.setOwnSeries(12, 'The Expanse', 2);
      final s = shelvesOf(shelfWorks(0)).$1.single;
      expect([for (final x in s.slots) x.finished], [true, false]);
      expect(slotNote(s.slots.first), 'Read');
      expect(s.next?.title, "Caliban's War");
      expect((Stats.finishedAs('paper'), Stats.finishedThisYear), (1, 0));
    });

    test('speed and time left', () async {
      await fresh();
      Store.addEbook(const Ebook(1, 'Dune', 'Frank Herbert', '', 'local:a'));
      expect(Stats.timeLeft(1), isNull);
      for (var p = 0; p <= 40; p++) {
        Stats.addReading(const Duration(seconds: 60), 1);
        Stats.reachedPage(1, p, 401);
      }
      Store.setProgress(1, 0.1);
      expect(Stats.timeLeft(1)! / 60000, closeTo(369, 2));
      expect(Stats.speed, closeTo(60, 2));
      Store.setPrintPages(1, 800); // two printed pages to a screen
      expect(Stats.speed, closeTo(117, 3));
      Store.setProgress(1, 1);
      expect(Stats.timeLeft(1), isNull);
    });

    test('the year in review', () async {
      await fresh();
      int on(int y, int m, int d) => DateTime(y, m, d, 12).millisecondsSinceEpoch;
      Log.add(ReadBook('a', 'Long One', 'Ann Ode', pages: 900, dates: [on(2025, 3, 9)], secs: 7200, days: {'2025-03-01': 3600, '2025-03-09': 3600}));
      Log.add(ReadBook('b', 'Quick One', 'Ann Ode', pages: 200, dates: [on(2025, 4, 2)], secs: 4000, days: {'2025-04-01': 2000, '2025-04-02': 2000}));
      Log.add(ReadBook('c', 'Old One', 'Bo Peep', pages: 1200, dates: [on(2019, 4, 2)]));
      Store.p.setString('st_days', jsonEncode({'2025-03-01': 3600, '2025-03-09': 3600, '2025-04-01': 2000, '2024-12-31': 9000}));
      final f = YearFacts.of(2025);
      expect((f.books.length, f.pages, f.secs, f.days, f.author, f.byAuthor, f.month), (2, 1100, 9200, 3, 'Ann Ode', 2, 'March'));
      expect((longest(f.books)!.title, fastest(f.books)!.title, fastest(f.books)!.took), ('Long One', 'Quick One', 2));
      expect(YearFacts.years(), [DateTime.now().year, if (DateTime.now().year != 2025) 2025, 2024, 2019]);
      expect((grouped(1234567), grouped(999), grouped(1000)), ('1,234,567', '999', '1,000'));
    });

    test('spines: thicker for longer books, in the colour of the cover', () {
      expect(spineWidth(200) < spineWidth(500) && spineWidth(500) < spineWidth(800), isTrue);
      expect((spineWidth(20), spineWidth(5000)), (30.0, 70.0));
      final px = <int>[for (var i = 0; i < 60; i++) ...[250, 250, 250, 255], for (var i = 0; i < 30; i++) ...[30, 60, 200, 255], for (var i = 0; i < 8; i++) ...[220, 30, 30, 255]];
      final c = mainColor(px)!;
      expect(c.b > c.r && c.b > c.g, isTrue); // the blue, not the white around it
      expect(asCloth(c).computeLuminance() < 0.2, isTrue);
    });
  });

  group('storage', () {
    test('what takes up room, and deleting it', () async {
      SharedPreferences.setMockInitialValues({});
      Store.p = await SharedPreferences.getInstance();
      Store.docs = Directory.systemTemp.createTempSync('room').path;
      Stats.init();
      File put(String rel, int n) => File(Store.path(rel))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List.filled(n, 1));
      put('imports/book1/a.html', 5000);
      put('imports/book12/a.pdf', 9000);
      put('imports/book3/one.html', 4000);
      put('imports/book99/new.html', 700); // someone is importing this right now
      put('audio/x/001.mp3', 20000);
      put('audio/gone/001.mp3', 3000);
      put('BadWolf-backup-2026-01-01.json', 100);
      put('past/abc.json', 60);
      Store.addEbook(const Ebook(1, 'Dune', 'Frank Herbert', '', 'local:imports/book1/a.html'));
      Store.addEbook(const Ebook(12, 'Manual', '', '', 'pdf:imports/book12/a.pdf'));
      Store.addEbook(const Ebook(31, 'Part One', 'Q', '', 'local:imports/book3/one.html'));
      Store.addEbook(const Ebook(32, 'Part Two', 'Q', '', 'local:imports/book3/one.html#2'));
      Store.addBook(const Book('x', 'Heard', 'Q'));
      Offline.save('x', ['audio/x/001.mp3', 'audio/x/001.mp3']);
      Offline.save('gone', ['audio/gone/001.mp3']);
      final l = await StorageScan.run();
      int of(Kind k) => l.where((x) => x.kind == k).fold(0, (n, x) => n + x.bytes);
      expect((of(Kind.audio), of(Kind.comics), of(Kind.ebooks), of(Kind.left), of(Kind.cache)), (20000, 9000, 9000, 3100, 60));
      expect(l.first.title, 'Heard');
      expect(l.any((x) => x.title == 'Part Two and 1 more'), isTrue);
      for (final x in l) {
        await x.delete();
      }
      expect(Store.ebooks(), isEmpty);
      expect(Store.library().single.title, 'Heard'); // it still streams
      expect((await StorageScan.run()), isEmpty);
      expect(File(Store.path('imports/book99/new.html')).existsSync(), isTrue);
    });

    test('a split book keeps its file until the last part is gone', () async {
      SharedPreferences.setMockInitialValues({});
      Store.p = await SharedPreferences.getInstance();
      Store.docs = Directory.systemTemp.createTempSync('parts').path;
      final f = File(Store.path('imports/book3/one.html'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1]);
      const a = Ebook(31, 'Part One', 'Q', '', 'local:imports/book3/one.html'), b = Ebook(32, 'Part Two', 'Q', '', 'local:imports/book3/two.html');
      Store.addEbook(a);
      Store.addEbook(b);
      Store.removeEbook(a);
      expect(f.existsSync(), isTrue);
      Store.removeEbook(b);
      expect(f.existsSync(), isFalse);
    });

    test('free space', () {
      Store.docs = Directory.systemTemp.path;
      final s = PhoneSpace.read()!;
      final df = '${Process.runSync('df', ['-k', '--output=size,avail', Store.docs]).stdout}'.split('\n')[1].trim().split(RegExp(r'\s+'));
      expect(s.total / 1024, closeTo(int.parse(df[0]), int.parse(df[0]) * 0.01));
      expect(s.free / 1024, closeTo(int.parse(df[1]), int.parse(df[0]) * 0.02));
      const phone = PhoneSpace(2000000000, 128000000000);
      expect(PhoneSpace.tooBig(1000000000, now: phone), isNull);
      expect(PhoneSpace.tooBig(1900000000, now: phone), contains('Not enough room'));
      expect((share(3, 1000), share(7, 100), share(0, 10)), ('<1%', '7%', '0%'));
    });
  });
}
