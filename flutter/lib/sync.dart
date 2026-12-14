import 'package:flutter/material.dart';

import 'data.dart';
import 'player.dart';
import 'reader.dart';
import 'ui.dart';

/// Links an ebook with its audiobook (same book) so you can flip between reading and listening.
/// Spots are matched by chapter name when the two share chapter titles, otherwise by how far through the book you are.
class Sync {
  static const _noise = {'the', 'a', 'an', 'of', 'and', 'unabridged', 'abridged', 'audiobook', 'book', 'novel', 'epub', 'pdf', 'mp3', 'm4b', 'ebook'};

  static List<String> _words(String s) {
    final t = s.toLowerCase().replaceAll('’', "'").replaceAll("sorcerer's", "philosopher's").replaceAll(RegExp(r"[^a-z0-9' ]"), ' ');
    return t.split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !_noise.contains(w) && int.tryParse(w) == null).toList();
  }

  static bool _noAuthor(String a) => a.trim().isEmpty || RegExp(r'in your torbox', caseSensitive: false).hasMatch(a);

  /// 0 = not the same book; higher = a closer match.
  static double _score(Ebook e, Book b) {
    final x = _words(e.title).toSet(), y = _words(b.title).toSet();
    if (x.isEmpty || y.isEmpty) return 0;
    if (!_noAuthor(e.author) && !_noAuthor(b.author)) {
      final p = _words(e.author).toSet(), q = _words(b.author).toSet();
      if (p.isNotEmpty && q.isNotEmpty && p.intersection(q).isEmpty) return 0;
    }
    final common = x.intersection(y).length;
    final jac = common / x.union(y).length;
    if (jac >= 0.7) return jac;
    // The audiobook's name often carries more (a book number, the narrator): fine if it holds the whole ebook title.
    final extra = y.difference(x).length;
    if (x.length >= 3 && common == x.length && extra <= 5) return 0.6 + 0.05 * (5 - extra) / 5;
    return 0;
  }

  static Book? audioFor(Ebook e) {
    final lib = Store.library();
    final saved = Store.p.getString('pair_e${e.id}');
    if (saved != null) {
      for (final b in lib) {
        if (b.id == saved) return b;
      }
    }
    Book? best;
    var top = 0.0;
    for (final b in lib) {
      final s = _score(e, b);
      if (s > top) {
        top = s;
        best = b;
      }
    }
    if (best != null) {
      Store.p.setString('pair_e${e.id}', best.id);
      Store.p.setInt('pair_a${best.id}', e.id);
    }
    return best;
  }

  static Ebook? bookFor(Book b) {
    final ebooks = Store.ebooks();
    final saved = Store.p.getInt('pair_a${b.id}');
    if (saved != null) {
      for (final e in ebooks) {
        if (e.id == saved) return e;
      }
    }
    Ebook? best;
    var top = 0.0;
    for (final e in ebooks) {
      final s = _score(e, b);
      if (s > top) {
        top = s;
        best = e;
      }
    }
    if (best != null) {
      Store.p.setString('pair_e${best.id}', b.id);
      Store.p.setInt('pair_a${b.id}', best.id);
    }
    return best;
  }

  static Future<List<Chapter>> chaptersOf(Book b) async {
    if (b.id.startsWith('tbx:')) {
      final parts = b.id.split(':');
      return TorBox.audioChapters(Store.apiKey, parts[1], int.parse(parts[2]), group: parts.length > 3 ? int.parse(parts[3].substring(1)) : null);
    }
    return IA.chapters(b.id);
  }

  static String _name(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'^\s*chapter\s+[\w-]+\s*[-:.–]?\s*'), '').replaceAll(RegExp(r'[^a-z ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The audio chapter whose name matches the ebook chapter you are in, or -1. Only a clear match counts.
  static int _byName(String ebookChapter, List<Chapter> chs) {
    final n = _name(ebookChapter);
    if (n.length < 4) return -1;
    final hits = <int>[
      for (var i = 0; i < chs.length; i++)
        if (_name(chs[i].title) == n) i,
    ];
    return hits.length == 1 ? hits.first : -1;
  }

  /// From the ebook: open the audiobook at the matching spot and start playing.
  static Future<void> listen(BuildContext context, Ebook e, double fraction, {String chapterLabel = ''}) async {
    final b = audioFor(e);
    if (b == null) return;
    toast(context, 'Finding the spot in the audiobook…');
    try {
      final chs = await chaptersOf(b);
      if (chs.isEmpty) return;
      var ch = chapterLabel.isNotEmpty ? _byName(chapterLabel, chs) : -1;
      final exact = ch >= 0;
      var posMs = 0;
      final f = fraction.clamp(0.0, 1.0).toDouble();
      if (!exact) {
        if (chs.every((c) => c.startMs != null && c.endMs != null)) {
          // Chapters with real times: go to the matching moment in the whole book, not just the matching chapter number.
          final target = (f * chs.last.endMs!).round();
          ch = chs.indexWhere((c) => target >= c.startMs! && target < c.endMs!);
          if (ch < 0) ch = chs.length - 1;
          posMs = (target - chs[ch].startMs!).clamp(0, 1 << 40).toInt();
        } else {
          ch = (f * chs.length).floor().clamp(0, chs.length - 1).toInt();
        }
      }
      if (!context.mounted) return;
      toast(context, exact ? 'Playing from chapter ${ch + 1}: ${chs[ch].title}' : 'Playing from about ${(f * 100).round()}% in (approximate)');
      await Audio.play(b, chs, ch, posMs);
      if (!exact && chs.length == 1) {
        // One long file: use its real length to land on the matching spot.
        final d = Audio.player.duration;
        if (d != null && f > 0.005) await Audio.player.seek(Duration(milliseconds: (d.inMilliseconds * f).round()));
      }
      if (context.mounted) Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
    } catch (x) {
      if (context.mounted) toast(context, "Couldn't open the audiobook: ${x.toString().replaceFirst('Exception: ', '')}");
    }
  }

  /// From the audiobook: set the ebook to the matching spot and open it.
  static Future<void> read(BuildContext context, Book b, Ebook e, int chapter, int posMs, int durMs) async {
    final n = Store.chapterCount(b.id);
    final within = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0).toDouble() : 0.0;
    final chs = Audio.chapters;
    final timed = chs.isNotEmpty && chapter >= 0 && chapter < chs.length && chs[chapter].startMs != null && (chs.last.endMs ?? 0) > 0;
    // With real chapter times, use the moment in the whole book; otherwise count chapters.
    final f = timed
        ? ((chs[chapter].startMs! + posMs) / chs.last.endMs!).clamp(0.0, 1.0).toDouble()
        : n > 0 ? ((chapter + within) / n).clamp(0.0, 1.0).toDouble() : 0.0;
    Store.setProgress(e.id, f);
    toast(context, 'Opening the ebook at about ${(f * 100).round()}% (approximate)');
    await openReader(context, e);
  }

  static String sameFormatNote(Ebook e) => audioFor(e) != null ? '  ·  Audiobook too' : '';
}
