import 'data.dart';

/// Links an ebook with its audiobook (same title and author) so one can pick up where the other left off.
/// The spot is worked out from how far through the book you are, so it lands near the right place, not on the exact word.
class Sync {
  static const _noise = {'the', 'a', 'an', 'of', 'and', 'unabridged', 'audiobook', 'book', 'novel', 'epub', 'pdf', 'mp3', 'm4b'};

  static Set<String> _words(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !_noise.contains(w)).toSet();

  static bool _same(String t1, String a1, String t2, String a2) {
    final x = _words(t1), y = _words(t2);
    if (x.isEmpty || y.isEmpty) return false;
    final common = x.intersection(y).length;
    if (common < (x.length < y.length ? x.length : y.length) || common * 10 < (x.length > y.length ? x.length : y.length) * 7) return false;
    final p = _words(a1), q = _words(a2);
    return p.isEmpty || q.isEmpty || p.intersection(q).isNotEmpty;
  }

  static Book? audioFor(Ebook e) {
    for (final b in Store.library()) {
      if (_same(e.title, e.author, b.title, b.author)) return b;
    }
    return null;
  }

  static Ebook? bookFor(Book b) {
    for (final e in Store.ebooks()) {
      if (_same(e.title, e.author, b.title, b.author)) return e;
    }
    return null;
  }

  /// Sets the audiobook to the chapter that matches how far through the ebook you are. Returns a message for the user.
  static String toAudio(Ebook e, Book b) {
    final n = Store.chapterCount(b.id);
    if (n < 1) return 'Open the audiobook once so the app knows its chapters, then try again.';
    final f = Store.progress(e.id).clamp(0.0, 1.0).toDouble();
    final ch = (f * n).floor().clamp(0, n - 1).toInt();
    Store.saveAudioProgress(b.id, ch, 0);
    return 'Audiobook set to the start of chapter ${ch + 1} of $n (about ${(f * 100).round()}% through).';
  }

  /// Sets the ebook to the spot matching where the audiobook is.
  static String toBook(Book b, Ebook e, int chapter, int posMs, int durMs) {
    final n = Store.chapterCount(b.id);
    if (n < 1) return 'The audiobook has no chapter count yet.';
    final within = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0).toDouble() : 0.0;
    final f = ((chapter + within) / n).clamp(0.0, 1.0).toDouble();
    Store.setProgress(e.id, f);
    return 'Ebook set to about ${(f * 100).round()}% through. Open it to continue there.';
  }
}
