import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'catalog.dart';
import 'covers.dart';
import 'data.dart';
import 'find.dart';
import 'library.dart';
import 'screens.dart';
import 'ui.dart';

// ---------- more like this ----------
//
// From what a book is about: Open Library's subjects for it, then the best rated books that share most of them. Apple's
// charts for its genre fill in when that finds little.

final _vague = RegExp(
    r'^(fiction|general|novels?|literature|series|stories|adult|juvenile.*|large type.*|accessible book|protected daisy|in library|internet archive.*|open library.*|overdrive|long now.*|translations.*|reading level.*|new york times.*|award.*|english.*|american (fiction|literature).*|.*bestseller.*|.*[:=].*|books? .*|fiction, general)$',
    caseSensitive: false);

/// The subjects worth matching on, most telling first.
List<String> tellingSubjects(Iterable<String> all) {
  final seen = <String>{};
  final out = <String>[];
  for (final raw in all) {
    final s = raw.trim();
    if (s.length < 4 || s.length > 45 || _vague.hasMatch(s) || RegExp(r'[^\x20-\x7e]').hasMatch(s) || !seen.add(s.toLowerCase())) continue;
    out.add(s);
  }
  return out.take(4).toList();
}

class Alike {
  final List<CatSeries> series;
  final List<CatBook> books;
  const Alike(this.series, this.books);
  bool get isEmpty => series.isEmpty && books.isEmpty;
}

final _alike = <String, Future<Alike>>{};

Future<Alike> moreLike(String title, String author, {String series = '', bool audio = false}) => _alike['$audio|${titleKey(title)}|$author'] ??= _find(title, author, series, audio).then((a) {
      if (a.isEmpty) _alike.remove('$audio|${titleKey(title)}|$author'); // worth asking again later
      return a;
    });

Map<String, dynamic> _bookJson(CatBook b) => {'e': b.e.toJson(), 'y': b.year, 'r': b.ratings, 's': b.series, 'n': b.number, if (b.audio != null) 'a': b.audio!.toJson()};
CatBook _bookFrom(Map j) => CatBook(Ebook.fromJson((j['e'] as Map).cast<String, dynamic>()),
    audio: j['a'] == null ? null : Ebook.fromJson((j['a'] as Map).cast<String, dynamic>()), year: j['y'] as int, ratings: j['r'] as int, series: '${j['s']}', number: j['n'] as int?);

Future<Alike> _find(String title, String author, String series, bool audio) async {
  // Asked once per book, then kept for a month. What you own by then is still left out.
  final key = 'like|$audio|${titleKey(title)}|$author';
  try {
    final kept = Kept.read(key, days: 30);
    if (kept != null && kept.$2) {
      final l = [for (final x in kept.$1 as List) _bookFrom(x as Map)];
      for (final x in l) {
        if (x.audio != null) Addons.markAudiobook(x.audio!.url);
      }
      return sortAlike(l, title: title, series: series, audio: audio ? (b) async => b.audio : null, owned: shelfWorks(0));
    }
  } catch (_) {}
  // The page itself comes first: its cover, copies and series don't wait behind this.
  await Future<void>.delayed(const Duration(seconds: 3));
  final short = Series.shortTitle(editionless(title));
  Future<List<Map>> ask(Map<String, String> q) async {
    try {
      final j = jsonDecode(await Net.text(Uri.https('openlibrary.org', '/search.json', q).toString()).timeout(const Duration(seconds: 15)));
      return [for (final d in ((j is Map ? j['docs'] : null) ?? []) as List) if (d is Map) d];
    } catch (_) {
      return const [];
    }
  }

  final subjects = <String>[];
  for (final d in await ask({'title': short, 'author': mainAuthor(author), 'limit': '3', 'fields': 'title,subject'})) {
    if (d['subject'] is List) subjects.addAll([for (final s in d['subject'] as List) '$s']);
  }
  final score = <String, double>{};
  final docs = <String, Map>{};
  final about = tellingSubjects(subjects);
  final lists = <List<Map>>[
    for (final s in about) // one after the other: the site stalls on people who ask everything at once
      await ask({'q': 'subject:"${s.replaceAll('"', '')}" AND language:eng', 'sort': 'rating', 'limit': '40', 'fields': 'key,title,author_name,cover_i,first_publish_year,series_name,ratings_count,edition_count'}),
  ];
  for (final l in lists) {
    for (final d in l) {
      final k = '${d['key']}';
      docs[k] = d;
      score[k] = (score[k] ?? 0) + 3;
    }
  }
  int n(Object? v) => v is num ? v.round() : 0;
  for (final k in docs.keys) {
    score[k] = score[k]! + math.log(n(docs[k]!['ratings_count']) + 1);
  }
  final found = <CatBook>[
    for (final k in docs.keys.toList()..sort((a, b) => score[b]!.compareTo(score[a]!)))
      if (docs[k] case final Map d when n(d['cover_i']) > 0)
        CatBook(Ebook(OL.idOf(k), '${d['title'] ?? ''}', d['author_name'] is List && (d['author_name'] as List).isNotEmpty ? '${(d['author_name'] as List).first}' : '', OL.coverUrl(n(d['cover_i']), '${d['title'] ?? ''}', d['author_name'] is List && (d['author_name'] as List).isNotEmpty ? '${(d['author_name'] as List).first}' : ''), 'ol:$k'),
            year: n(d['first_publish_year']),
            ratings: n(d['ratings_count']),
            series: (d['series_name'] is List && (d['series_name'] as List).isNotEmpty ? '${(d['series_name'] as List).first}' : (d['series_name'] is String ? '${d['series_name']}' : '')).replaceAll(RegExp(r'\s*[#(].*$'), '').trim()),
  ];
  if (found.length < 12) {
    final g = browseGenres.where((g) => subjects.any((s) => s.toLowerCase().contains(g.$1.toLowerCase().split(' ').first))).firstOrNull;
    if (g != null) {
      try {
        for (final e in await AppleBooks.chart(genre: g.$2).timeout(const Duration(seconds: 12))) {
          final h = SeriesHint.parse(e.title);
          found.add(CatBook(e, series: h?.series ?? '', number: h?.number));
        }
      } catch (_) {}
    }
  }
  final a = await sortAlike(found, title: title, series: series, audio: audio ? _audio : null, owned: shelfWorks(0));
  final keep = audio ? [for (final s in a.series) ...s.books, ...a.books] : found.take(120).toList();
  if (!a.isEmpty) unawaited(Kept.write(key, [for (final b in keep) _bookJson(b)]));
  return a;
}

/// The audiobook of a book, if Apple's catalog has it.
Future<Ebook?> _audio(CatBook b) async {
  try {
    final hits = await AppleBooks.audiobooks('${Series.shortTitle(b.title)} ${b.author}').timeout(const Duration(seconds: 12));
    return hits.where((h) => titleKey(h.title) == titleKey(b.title) && sameWriter(h.author, b.author)).firstOrNull;
  } catch (_) {
    return null;
  }
}

/// Leaves out what you have, this book and its own series, box sets and foreign editions; at most two books per author.
/// [audio] looks for the audiobook of each: only books that have one stay.
Future<Alike> sortAlike(List<CatBook> found, {required String title, String series = '', Future<Ebook?> Function(CatBook)? audio, List<Work> owned = const []}) async {
  final mine = {for (final w in owned) titleKey(w.title)}, mySeries = {for (final w in owned) if ((w.series ?? '').isNotEmpty) seriesKey(w.series!)};
  final own = seriesKey(series);
  final perAuthor = <String, int>{};
  final names = <String>{};
  final s = <CatBook>[], b = <CatBook>[];
  for (final x in found) {
    if (x.title.isEmpty || !x.english || isBoxSet(x.title) || isAboutBook(x.title) || x.kind.isNotEmpty) continue;
    if (titleKey(x.title) == titleKey(title) || mine.contains(titleKey(x.title))) continue;
    if (x.series.isNotEmpty) {
      final k = seriesKey(x.series);
      if (k == own || mySeries.contains(k) || !names.add(k)) continue;
      if (s.length < 14) s.add(x);
      continue;
    }
    if (own.isNotEmpty && _within(x.title, series)) continue;
    final a = x.author.toLowerCase();
    if ((perAuthor[a] ?? 0) >= 2) continue;
    perAuthor[a] = (perAuthor[a] ?? 0) + 1;
    if (b.length < 18) b.add(x);
  }
  if (audio != null) {
    // A few at a time: the catalog turns away anyone who asks too fast.
    Future<List<CatBook>> heard(List<CatBook> l) async {
      final out = <CatBook>[];
      for (var i = 0; i < l.length && i < 9; i += 3) {
        final part = l.skip(i).take(3).toList();
        final a = await Future.wait(part.map(audio));
        for (var k = 0; k < part.length; k++) {
          if (a[k] != null) out.add(part[k]..audio = a[k]);
        }
      }
      return out;
    }

    final hs = await heard(s), hb = await heard(b);
    return Alike([for (final x in hs) CatSeries(x.series, x.author, [x])], hb);
  }
  return Alike([for (final x in s.take(10)) CatSeries(x.series, x.author, [x])], b.take(12).toList());
}

bool _within(String title, String series) {
  final w = Meta.words(series);
  return w.isNotEmpty && Meta.words(title).containsAll(w);
}

/// Under a book: series like its series, and books like it. Audiobooks get audiobooks.
class MoreLike extends StatelessWidget {
  final String title, author, series;
  final bool audio;
  const MoreLike({super.key, required this.title, required this.author, this.series = '', this.audio = false});

  @override
  Widget build(BuildContext context) {
    if (author.trim().isEmpty || author == 'In your TorBox') return const SizedBox.shrink();
    return FutureBuilder<Alike>(
      future: moreLike(title, author, series: series, audio: audio),
      builder: (context, s) {
        final a = s.data;
        if (a == null || a.isEmpty) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (a.series.isNotEmpty) ...[
            sectionTitle('Similar series'),
            SizedBox(
              height: 166 + 8 + MediaQuery.textScalerOf(context).scale(52),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: a.series.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (context, i) {
                  final x = a.series[i], b = x.books.first;
                  return Pressable(
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SeriesPage(x))),
                    child: SizedBox(
                      width: 112,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Cover(audio ? (b.audio ?? b.e).cover : b.e.cover, width: 112, height: 166, audio: audio),
                        const SizedBox(height: 8),
                        Text(x.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.25, fontWeight: FontWeight.w600)),
                        Text(x.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
                      ]),
                    ),
                  );
                },
              ),
            ),
          ],
          if (a.books.isNotEmpty) ...[
            sectionTitle(audio ? 'Audiobooks like this' : 'Books like this'),
            coverRow(context, [for (final b in a.books) Item.e(audio ? b.audio ?? b.e : b.e)]),
          ],
        ]);
      },
    );
  }
}
