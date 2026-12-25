import 'dart:async';

import 'package:flutter/material.dart';

import 'catalog.dart';
import 'data.dart';
import 'library.dart';
import 'packs.dart';
import 'player.dart';
import 'readlog.dart';
import 'screens.dart';
import 'ui.dart';

// ---------- the one symbol on a cover ----------
//
// Filled in: it's on this phone. An outline: it isn't. One check: it's yours. Two checks: you finished it. A ring with a
// percent: you're reading or hearing it. A blue ring: it's coming in.

enum MarkKind { none, mine, reading, downloading, finished }

class BookMark {
  final MarkKind kind;
  final bool phone;
  final double part; // of the ring, 0 to 1
  final Work? work;
  const BookMark(this.kind, {this.phone = false, this.part = 0, this.work});

  bool get finished => kind == MarkKind.finished;

  String get words => [
        switch (kind) {
          MarkKind.none => '',
          MarkKind.mine => 'In your library',
          MarkKind.reading => '${percent}% done',
          MarkKind.downloading => 'Downloading',
          MarkKind.finished => 'Finished',
        },
        if (phone) 'On this phone',
      ].where((x) => x.isNotEmpty).join(', ');

  /// Never 0 for one you've begun, nor 100 for one that isn't done.
  int get percent => (part * 100).round().clamp(1, 99);
}

/// Of these, the one with this title by this writer. When a writer is missing only a title of two words or more is enough:
/// better to miss one than to mark one that isn't it.
T? matchBook<T>(Map<String, List<T>> by, String title, String author, (String, String) Function(T) of) {
  final who = author == 'In your TorBox' ? '' : author.trim(), kind = adaptationOf(title, who, '');
  for (final k in {titleKey(title), titleKey(bareTitle(title))}) {
    if (k.isEmpty) continue;
    for (final x in by[k] ?? <T>[]) {
      final (t, a) = of(x);
      if (adaptationOf(t, a, '') != kind) continue;
      if (who.isEmpty || a.trim().isEmpty ? k.contains(' ') : sameWriter(a, who)) return x;
    }
  }
  return null;
}

/// "Big Little Truths: Reese's Book Club" is Big Little Truths.
String bareTitle(String t) => t.replaceFirst(RegExp(r'\s*[:(\[]\s*[^:]*\b(book club|pick|bestseller|bestselling|movie tie-in|tv tie-in|tie-in|edition)\b.*$', caseSensitive: false), '').trim();

List<ReadBook>? _readOf;
Map<String, List<ReadBook>> _readBy = {};

/// On your Books read shelf, also when the book itself was deleted, or was never in the app.
ReadBook? readBefore(String title, String author) {
  final l = Log.all();
  if (!identical(l, _readOf)) {
    _readOf = l;
    _readBy = {};
    for (final b in l) {
      for (final k in {titleKey(b.title), titleKey(bareTitle(b.title))}) {
        (_readBy[k] ??= []).add(b);
      }
    }
  }
  return matchBook(_readBy, title, author, (b) => (b.title, b.author));
}

BookMark markOf(Item i) => _mark(mineOf(i), i.title, i.author, i.ebook?.isLocal ?? false);
BookMark markOfWork(Work w) => _mark(w, w.title, w.author, false);

BookMark _mark(Work? w, String title, String author, bool local) {
  final phone = local || (w?.onPhone ?? false);
  // Coming in: an audiobook being saved, or something picked for this book that TorBox is still fetching.
  final id = w?.b?.id, saving = id == null ? null : Offline.progress.value[id];
  if (saving != null) return BookMark(MarkKind.downloading, part: Coming.part(id!), work: w);
  if (!phone) {
    final p = Coming.of(title, author);
    if (p != null) return BookMark(MarkKind.downloading, part: p, work: w);
  }
  if (w != null) {
    bool again(String k) => Store.p.getBool('again_$k') ?? false;
    final anew = (w.e != null && again('e${w.e!.id}')) || (w.b != null && again('a${w.b!.id}'));
    if (w.started && w.along < 0.99 && (!w.finished || (anew && w.along > 0))) return BookMark(MarkKind.reading, phone: phone, part: w.along, work: w);
    if (w.finished) return BookMark(MarkKind.finished, phone: phone, work: w);
  }
  if (readBefore(title, author) != null) return BookMark(MarkKind.finished, phone: phone, work: w);
  return w == null && !phone ? const BookMark(MarkKind.none) : BookMark(MarkKind.mine, phone: phone, work: w);
}

/// What TorBox is still fetching for books you picked.
class Coming {
  static final now = ValueNotifier<List<(String, String, double)>>(const []); // title, writer, how far
  static Timer? _t;

  static double part(String id) {
    final p = Offline.progress.value[id], b = Offline.bytes.value[id];
    if (p == null || p.$2 <= 0) return 0;
    return ((p.$1 + (b != null && b.$2 > 0 ? b.$1 / b.$2 : 0)) / p.$2).clamp(0.0, 1.0).toDouble();
  }

  static double? of(String title, String author) {
    if (now.value.isEmpty) return null;
    final by = <String, List<(String, String, double)>>{};
    for (final x in now.value) {
      (by[titleKey(x.$1)] ??= []).add(x);
    }
    return matchBook(by, title, author, (x) => (x.$1, x.$2))?.$3;
  }

  /// Handed every list of downloads the app gets from TorBox.
  static void take(List<TbDownload> l) {
    final out = <(String, String, double)>[];
    for (final d in l) {
      if (d.finished || d.failed) continue;
      final p = Pick.of(d.kind, d.id);
      if (p != null) out.add((p.title, p.author, (d.progress > 1 ? d.progress / 100 : d.progress).clamp(0.0, 1.0).toDouble()));
    }
    if (out.isEmpty && now.value.isEmpty) return;
    now.value = out;
    _t?.cancel();
    if (out.isEmpty) return;
    _t = Timer(const Duration(seconds: 15), () {
      if (Store.apiKey.isNotEmpty) TorBox.downloads(Store.apiKey, refresh: true).then((_) {}, onError: (_) {});
    });
  }
}

/// The symbol itself. [cover]: how wide the cover is that it goes on.
class MarkDot extends StatelessWidget {
  final BookMark Function() mark;
  final double cover;
  const MarkDot(this.mark, {super.key, this.cover = 112});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([Offline.progress, Coming.now]),
        builder: (context, _) {
          final m = mark(), id = m.work?.b?.id;
          if (m.kind == MarkKind.downloading && id != null && Offline.busy(id)) {
            return ValueListenableBuilder(valueListenable: Offline.bytes, builder: (_, __, ___) => _dot(m, Coming.part(id)));
          }
          return _dot(m, m.part);
        },
      );

  Widget _dot(BookMark m, double part) {
    if (m.kind == MarkKind.none) return const SizedBox.shrink();
    const dark = Color(0xF50A0D12), track = Color(0xFF3A4555);
    final small = cover < 80, ring = m.kind == MarkKind.reading || m.kind == MarkKind.downloading;
    final size = m.kind == MarkKind.reading && !small ? 38.0 : (small ? 20.0 : 26.0);
    final color = switch (m.kind) { MarkKind.finished => C.amber, MarkKind.downloading => C.blue, _ => C.accent };
    final icon = switch (m.kind) { MarkKind.finished => Icons.done_all, MarkKind.downloading => Icons.arrow_downward, MarkKind.reading => Icons.bookmark, _ => Icons.check };
    final full = m.phone && !(m.kind == MarkKind.downloading), ink = full ? Colors.black : color;
    final inner = size - 4;
    return Semantics(
      label: m.words,
      child: ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: const BoxDecoration(color: dark, shape: BoxShape.circle),
          child: SizedBox(
            width: inner,
            height: inner,
            child: ring
                ? Stack(alignment: Alignment.center, fit: StackFit.expand, children: [
                    Padding(padding: const EdgeInsets.all(1.3), child: CircularProgressIndicator(value: m.kind == MarkKind.reading ? m.percent / 100 : part, strokeWidth: small ? 2.2 : 2.6, color: color, backgroundColor: track)),
                    Center(
                      child: Container(
                        width: inner - (small ? 6.5 : 7.5),
                        height: inner - (small ? 6.5 : 7.5),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: full ? color : null, shape: BoxShape.circle),
                        child: m.kind == MarkKind.reading && !small
                            ? Text('${m.percent}%', maxLines: 1, softWrap: false, textScaler: TextScaler.noScaling, style: TextStyle(color: ink, fontSize: 11, height: 1, letterSpacing: -0.4, fontWeight: FontWeight.w800))
                            : Icon(icon, size: small ? 8.5 : 13, color: ink),
                      ),
                    ),
                  ])
                : DecoratedBox(
                    decoration: BoxDecoration(color: full ? color : null, shape: BoxShape.circle, border: full ? null : Border.all(color: color, width: small ? 1.6 : 2)),
                    child: Icon(icon, size: small ? 11.5 : 15, color: ink),
                  ),
          ),
        ),
      ),
    );
  }
}
