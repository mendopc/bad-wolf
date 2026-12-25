import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'data.dart';
import 'find.dart';
import 'library.dart';
import 'packs.dart';
import 'pages.dart';
import 'player.dart';
import 'reader.dart';
import 'readlog.dart';
import 'ui.dart';

// Something shown on a shelf: an ebook or an audiobook.
class Item {
  final Ebook? ebook;
  final Book? audio;
  const Item.e(Ebook e)
      : ebook = e,
        audio = null;
  const Item.a(Book b)
      : audio = b,
        ebook = null;

  String get title => ebook?.title ?? audio!.title;
  String get author => ebook?.author ?? audio!.author;
  String get cover => ebook?.cover ?? audio!.cover;
}


// ---------- shared pieces ----------

List<Item> recentItems() {
  final out = <(int, Item)>[];
  for (final e in Store.ebooks()) {
    final t = Store.lastRead(e.id);
    if (t > 0 || Store.progress(e.id) > 0) out.add((t, Item.e(e)));
  }
  for (final b in Store.library()) {
    final t = Store.lastPlayed(b.id);
    if (t > 0 || Store.audioProgress(b.id) != null) out.add((t, Item.a(b)));
  }
  out.sort((a, b) => b.$1.compareTo(a.$1));
  return out.map((x) => x.$2).toList();
}

String readLabel(Item i) {
  final e = i.ebook;
  if (e != null) {
    final pct = (Store.progress(e.id) * 100).round();
    // Opened, or a page or two in.
    return pct >= 99 ? 'Finished' : (pct < 1 ? 'Just started' : '$pct% read');
  }
  final pr = Store.audioProgress(i.audio!.id);
  return pr == null ? 'Audiobook' : 'Chapter ${pr.chapter + 1}  ·  ${fmtMs(pr.positionMs)}';
}

// ---------- "already on this phone" check marks ----------

int _indexAt = -1;
Set<String> _localIndex = {};

String _bookKey(String title, String author) {
  final t = (Meta.words(title.split(RegExp(r'[:;(]')).first).toList()..sort()).join(' ');
  final a = Meta.words(author).where((w) => w.length > 2).toList();
  return '$t|${a.isEmpty ? '' : a.last}';
}

/// True when this book is saved on the phone: an imported or downloaded ebook (matched by title and author, so
/// the same book from Home, Search or a series row counts too), or an audiobook saved for offline.
bool onDevice(Item i) {
  if (i.audio != null) return Offline.isComplete(i.audio!.id);
  final e = i.ebook!;
  if (e.isLocal) return true;
  if (_indexAt != appChanged.value) {
    _indexAt = appChanged.value;
    _localIndex = {
      for (final x in Store.ebooks().where((x) => x.isLocal)) ...[_bookKey(x.title, x.author), _bookKey(x.title, '')]
    };
  }
  return _localIndex.contains(_bookKey(e.title, e.author)) || (e.author.isEmpty && _localIndex.contains(_bookKey(e.title, '')));
}

/// The finish flag: you finished this book. The green check means it's in your library.
const finishedIcon = Icons.sports_score;

/// A cover with small marks: a flag when you've finished it, a green check when it's in your library ([mark]: only where
/// books that aren't yours show up too), and a download mark when it's saved on this phone.
Widget coverWithCheck(Item i, {double width = 110, double height = 160, double radius = 12, bool mark = false}) {
  final e = i.ebook, b = i.audio;
  final cover = Cover(i.cover, width: width, height: height, radius: radius, audio: b != null);
  final w = mark ? mineOf(i) : null;
  final saved = onDevice(i) || (w?.onPhone ?? false), done = Stats.isFinished(e != null ? 'e${e.id}' : 'a${b!.id}') || (w?.finished ?? false);
  if (!saved && !done && w == null) return cover;
  final size = width < 80 ? 17.0 : 21.0;
  final both = w != null && w.both ? 'Ebook and audiobook in your library' : (w?.e != null ? 'Ebook in your library' : 'Audiobook in your library');
  return Stack(children: [
    cover,
    if (done || w != null)
      Positioned(
        top: 5,
        right: 5,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: done ? C.amber : C.accent, shape: BoxShape.circle),
          child: Icon(done ? finishedIcon : Icons.check, size: size * 0.7, color: Colors.black, semanticLabel: done ? 'Finished' : both),
        ),
      ),
    // Which way you have it, when it's not only the one shown here.
    if (w?.b != null)
      Positioned(
        bottom: 5,
        left: 5,
        child: Container(
          height: size,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(color: const Color(0xD90A0D12), borderRadius: BorderRadius.circular(7)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (w!.e != null) ...[Icon(Icons.menu_book, size: size * 0.62, color: C.accent), const SizedBox(width: 3)],
            Icon(Icons.headphones, size: size * 0.62, color: C.accent),
          ]),
        ),
      ),
    if (saved)
      Positioned(
        bottom: 5,
        right: 5,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: const Color(0xD90A0D12), borderRadius: BorderRadius.circular(7)),
          child: Icon(Icons.download_done, size: size * 0.68, color: C.text),
        ),
      ),
  ]);
}

void openItem(BuildContext context, Item i) {
  final e = i.ebook;
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => e != null ? EbookDetail(e) : AudioDetail(i.audio!)));
}

/// How far along a book is, 0 to 1, or null when it hasn't been started.
double? alongOf(Item i) {
  final e = i.ebook;
  if (e != null) {
    final p = Store.progress(e.id);
    return p > 0 ? p : null;
  }
  final p = Store.audioProgress(i.audio!.id), n = Store.chapterCount(i.audio!.id);
  return p == null || n == 0 ? null : p.chapter / n;
}

/// Opens your own copy when you have one, with your place in it, else the book's page.
void openCover(BuildContext context, Item i) {
  final w = mineOf(i);
  w == null ? openItem(context, i) : openWork(context, w);
}

Widget coverCard(BuildContext context, Item i, {String? note, bool mark = true}) {
  final along = note == null ? null : alongOf(i);
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6),
    child: Pressable(
      onTap: () => mark ? openCover(context, i) : openItem(context, i),
      onLongPress: () => bookMenu(context, mark ? mineOf(i)?.item ?? i : i),
      child: SizedBox(
        width: 112,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          coverWithCheck(i, width: 112, height: 166, mark: mark),
          const SizedBox(height: 8),
          Text(i.title, maxLines: along == null ? 2 : 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13.5, height: 1.25, fontWeight: FontWeight.w600)),
          if (along != null) Padding(padding: const EdgeInsets.only(top: 6, bottom: 4), child: bar(along, C.accent, height: 3.5)),
          Text(note ?? (i.author.isEmpty ? (isAudiobook(i) ? 'Audiobook' : 'Ebook') : i.author),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12)),
        ]),
      ),
    ),
  );
}

/// A cover in a grid, as wide as its column.
Widget gridCover(BuildContext context, Item i, double w) {
  final along = alongOf(i);
  return Pressable(
    onTap: () => openCover(context, i),
    onLongPress: () => bookMenu(context, mineOf(i)?.item ?? i),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      coverWithCheck(i, width: w, height: w * 1.5, mark: true),
      const SizedBox(height: 7),
      if (along != null) Padding(padding: const EdgeInsets.only(bottom: 5), child: bar(along, C.accent, height: 3.5)),
      Text(i.title, maxLines: along != null ? 1 : 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 13, height: 1.25, fontWeight: FontWeight.w600)),
      if (along != null) Text(readLabel(i), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 11.5)),
    ]),
  );
}

const _rowHeight = 242.0;

// Grey cover-shaped boxes, the same size as a loaded row.
Widget placeholderRow() => Shimmer(child: SizedBox(
      height: _rowHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [
          for (var k = 0; k < 6; k++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(width: 112, height: 166, decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(12))),
                const SizedBox(height: 10),
                Container(height: 10, width: 84, decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(4))),
              ]),
            ),
        ],
      ),
    ));

Widget coverRow(BuildContext context, List<Item> items, {String Function(Item)? note, bool mark = true}) => SizedBox(
      height: _rowHeight,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        itemCount: items.length,
        itemBuilder: (context, k) => coverCard(context, items[k], note: note?.call(items[k]), mark: mark),
      ),
    );

/// Whether an item is an audiobook (addon items say which in their own listing).
bool isAudiobook(Item i) => i.audio != null || Addons.typeOf(i.ebook!) == 'audiobook';

Widget listEntry(BuildContext context, Item i, String subtitle) {
  final along = alongOf(i);
  return InkWell(
    onTap: () => openItem(context, i),
    onLongPress: () => bookMenu(context, i),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(children: [
        coverWithCheck(i, width: 54, height: 80, radius: 9),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(i.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 15.5, height: 1.25, fontWeight: FontWeight.w600)),
            const SizedBox(height: 3),
            Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13)),
            if (along != null) Padding(padding: const EdgeInsets.only(top: 7), child: bar(along, C.accent, height: 3.5)),
          ]),
        ),
        const SizedBox(width: 4),
        IconButton(tooltip: 'More', icon: const Icon(Icons.more_vert, color: C.muted, size: 20), onPressed: () => bookMenu(context, i)),
      ]),
    ),
  );
}

// ---------- long-press menu ----------

Future<void> bookMenu(BuildContext context, Item i, {VoidCallback? onSelect}) async {
  final opts = <(String, IconData, FutureOr<void> Function())>[];
  final e = i.ebook;
  final b = i.audio;
  if (e != null) {
    final pct = (Store.progress(e.id) * 100).round();
    final readable = e.isLocal || e.url.startsWith('http');
    opts.add((pct > 0 ? 'Resume ($pct%)' : 'Open', Icons.menu_book, () async {
      if (readable) {
        await openReader(context, e);
      } else {
        openItem(context, i);
      }
    }));
    if (readable) {
      opts.add(('Start from the beginning', Icons.restart_alt, () {
        Stats.startOver('e${e.id}');
        Store.setProgress(e.id, 0);
        refreshApp(); // the Reading tile must not keep counting it
        return openReader(context, e);
      }));
    }
    if (pct > 0) {
      opts.add(('Clear progress', Icons.clear_all, () {
        Store.setProgress(e.id, 0);
        Stats.unfinish('e${e.id}');
        refreshApp();
      }));
    }
    if (Stats.isFinished('e${e.id}')) {
      opts.add(('Mark as unread', Icons.remove_done, () {
        Stats.unfinish('e${e.id}');
        Log.unread('e${e.id}');
        Store.setProgress(e.id, 0);
        refreshApp();
      }));
    } else {
      opts.add(('Mark as finished', Icons.check_circle_outline, () {
        Store.setProgress(e.id, 1);
        Stats.finish('e${e.id}');
        refreshApp();
      }));
    }
    opts.add(('Book details', Icons.info_outline, () => openItem(context, i)));
    if (Store.ebooks().any((x) => x.id == e.id)) {
      opts.add(('Change cover', Icons.image_outlined, () => changeCover(context, e)));
      opts.add(('Set series', Icons.format_list_numbered, () {
        final own = Store.ownSeries(e.id);
        seriesDialog(context, own?.$1 ?? Store.seriesOf(e.title, e.author) ?? '', own?.$2, (s, n) => Store.setOwnSeries(e.id, s, n));
      }));
      opts.add(('Fix name and cover', Icons.auto_fix_high, () => offerCleanup(context, e, quiet: false)));
      opts.add(('Edit name', Icons.edit, () => renameDialog(context, e.title, e.author, (t, a) {
            final renamed = e.copyWith(title: t, author: a);
            Store.updateEbook(renamed);
            matchAfterRename(context, renamed);
          })));
      opts.add((e.isLocal ? 'Delete from this device' : 'Remove from Library', Icons.delete_outline, () async {
        if (await confirm(context, '${e.isLocal ? 'Delete' : 'Remove'} “${e.title}”?',
            e.isLocal ? "This deletes the book's file from this phone. You can't undo this." : 'Your place in it will be forgotten.')) {
          Store.removeEbook(e);
          refreshApp();
        }
      }));
    }
  } else if (b != null) {
    final pr = Store.audioProgress(b.id);
    final inLibrary = Store.library().any((x) => x.id == b.id);
    // Listening first, then the book's status, then its details, then what you can change, then removing it.
    opts.add((pr != null ? 'Resume' : 'Play', Icons.play_arrow, () => openItem(context, i)));
    if (pr != null) {
      opts.add(('Start from the beginning', Icons.restart_alt, () {
        Stats.startOver('a${b.id}');
        Store.clearAudioProgress(b.id);
        refreshApp();
      }));
    }
    if (Stats.isFinished('a${b.id}')) {
      opts.add(('Mark as unlistened', Icons.remove_done, () {
        Stats.unfinish('a${b.id}');
        Log.unread('a${b.id}');
        Store.clearAudioProgress(b.id);
        refreshApp();
      }));
    } else {
      opts.add(('Mark as finished', Icons.check_circle_outline, () {
        Stats.finish('a${b.id}');
        refreshApp();
      }));
    }
    opts.add(('Book details', Icons.info_outline, () => openItem(context, i)));
    if (inLibrary) {
      opts.add(('Change cover', Icons.image_outlined, () => changeAudioCover(context, b)));
      opts.add(('Set series', Icons.format_list_numbered, () {
        final own = Store.ownAudioSeries(b.id);
        seriesDialog(context, Store.audioSeries(b) ?? '', own?.$2, (s, n) {
          Store.setOwnAudioSeries(b.id, s, n);
          if (s.trim().isEmpty) Store.setSeriesOf(b.title, b.author, '');
        });
      }));
      opts.add(('Fix name and cover', Icons.auto_fix_high, () => fixAudiobook(context, b)));
      opts.add(('Edit name', Icons.edit, () => renameDialog(context, b.title, b.author == 'In your TorBox' ? '' : b.author, (t, a) {
            Store.nameBook(b.id, t, a, byHand: true);
            matchAudioAfterRename(context, Book(b.id, t, a));
          })));
      opts.add(('Remove from Library', Icons.delete_outline, () async {
        final saved = Offline.files(b.id).any((f) => f.isNotEmpty);
        if (!saved) {
          if (await confirm(context, 'Remove “${b.title}”?', 'Your place in it will be forgotten.')) {
            Store.removeBook(b.id);
            refreshApp();
          }
          return;
        }
        // 0 = cancel, 1 = Library only (the saved audio stays on the phone), 2 = also delete the saved audio.
        final pick = await showDialog<int>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Remove “${b.title}”?'),
            content: const Text('Your place in it will be forgotten. This book is also saved on this phone for offline listening.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, 0), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.pop(ctx, 1), child: const Text('Keep the audio')),
              TextButton(onPressed: () => Navigator.pop(ctx, 2), child: const Text('Delete the audio too')),
            ],
          ),
        );
        if (pick == null || pick == 0) return;
        if (pick == 2) await Offline.remove(b.id);
        Store.removeBook(b.id);
        refreshApp();
      }));
    }
  }
  if (onSelect != null) opts.insert(math.min(1, opts.length), ('Select', Icons.checklist, onSelect));
  final pick = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        sheetHead(''),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
          child: Row(children: [
            Cover(i.cover, width: 44, height: 64, radius: 8, audio: i.audio != null),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(i.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 17, height: 1.2, fontWeight: FontWeight.w700)),
                if (i.author.isNotEmpty) Text(i.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13.5)),
              ]),
            ),
          ]),
        ),
        const Divider(),
        for (var k = 0; k < opts.length; k++)
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            leading: Icon(opts[k].$2, color: opts[k].$2 == Icons.delete_outline ? C.red : C.muted),
            title: Text(opts[k].$1, style: TextStyle(color: opts[k].$2 == Icons.delete_outline ? C.red : C.text, fontSize: 15.5)),
            onTap: () => Navigator.pop(ctx, k),
          ),
      ]),
    ),
  );
  if (pick != null && context.mounted) await opts[pick].$3();
}

Future<bool> confirm(BuildContext context, String title, String msg, {String yes = 'Yes'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
        ],
      ),
    ) ??
    false;

Future<void> renameDialog(BuildContext context, String title, String author, void Function(String, String) save) async {
  final t = TextEditingController(text: title), a = TextEditingController(text: author);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Edit name'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: t, decoration: const InputDecoration(labelText: 'Title')),
        TextField(controller: a, decoration: const InputDecoration(labelText: 'Author')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ),
  );
  if (ok == true && t.text.trim().isNotEmpty) {
    save(t.text.trim(), a.text.trim());
    refreshApp();
  }
}

/// Lets the user name a book's series and its number by hand, for books the online sources don't know.
/// Leave the series empty to forget it.
Future<void> seriesDialog(BuildContext context, String known, int? number, void Function(String, int?) save) async {
  final name = TextEditingController(text: known);
  final numField = TextEditingController(text: number?.toString() ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Set series'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, decoration: const InputDecoration(labelText: 'Series (empty to clear)')),
        TextField(controller: numField, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Book number (1, 2, 3...)')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ),
  );
  if (ok == true) {
    save(name.text, int.tryParse(numField.text.trim()));
    refreshApp();
  }
}

/// True when a name already looks like a real title and author, not a file name:
/// no underscores, file extensions, [tags], (retail)/(epub) notes, "Author - Title" dashes or site names.
bool looksClean(String title, String author) {
  if (author.trim().isEmpty || title.trim().isEmpty) return false;
  final t = title.trim();
  if (t.contains('_') || t.contains('[') || t.contains(']')) return false;
  if (RegExp(r'\.(epub|pdf|mobi|azw3?|cbz|cbr|txt|fb2)$', caseSensitive: false).hasMatch(t)) return false;
  if (RegExp(r'\((retail|epub|pdf|mobi|azw3?|kindle|ebook|z-?lib[^)]*|anna[^)]*)\)', caseSensitive: false).hasMatch(t)) return false;
  if (t.contains(' - ') || RegExp(r'\w\.\w+\.\w').hasMatch(t)) return false; // "Author - Title", "Dots.For.Spaces"
  return true;
}

/// Two author names share a surname-sized word ("J.K. Rowling" and "Rowling, J. K." do; Hugh Howey and Tami Hoag don't).
bool sameAuthor(String a, String b) {
  final x = Meta.words(a).where((w) => w.length > 2).toSet();
  final y = Meta.words(b).where((w) => w.length > 2).toSet();
  return x.isEmpty || y.isEmpty || x.any(y.contains);
}

/// After you rename a book yourself: find that book on Open Library and use its exact title, author and cover.
/// Your name is the guide, so no question is asked; it only changes when the match is clearly that book.
Future<void> matchAfterRename(BuildContext context, Ebook e) async {
  toast(context, 'Looking up ${e.title}…');
  BookMatch? m;
  try {
    m = await Meta.lookup(e.title, author: e.author).timeout(const Duration(seconds: 30));
  } catch (_) {}
  if (!context.mounted) return;
  final ok = m != null &&
      (e.author.trim().isEmpty || sameAuthor(e.author, m.author)) &&
      Meta.similar(m.title.split(RegExp(r'[:;(]')).first, e.title);
  if (!ok) {
    toast(context, 'Saved your name. No matching book found to tidy it up.');
    return;
  }
  final found = m!;
  final u = e.copyWith(
    title: found.title,
    author: found.author.isNotEmpty ? found.author : e.author,
    cover: found.cover.isNotEmpty ? found.cover : e.cover,
  );
  Store.updateEbook(u);
  refreshApp();
  toast(context, 'Matched: ${u.title}${u.author.isNotEmpty ? ' by ${u.author}' : ''}');
}

// Looks the book up in Open Library and asks before using the cleaner name.
// quiet (after a download or import): only for names that look like file names, never for one that's already clean.
Future<Ebook> offerCleanup(BuildContext context, Ebook e, {bool quiet = true}) async {
  // A PDF or comic cover is just its first page, which is often a blank page or a spine scan: use the real cover when Open Library has one.
  final weakCover = e.cover.isEmpty || e.url.startsWith('pdf:') || e.url.startsWith('cbz:');
  final clean = quiet && looksClean(e.title, e.author);
  if (clean && !weakCover) return e;
  BookMatch? m;
  try {
    m = await Meta.lookup(e.title, author: e.author).timeout(const Duration(seconds: 30));
  } catch (_) {}
  if (!context.mounted) return e;
  // A different author means a different book ("Dust" by Hugh Howey isn't "Dust to Dust" by Tami Hoag).
  if (m != null && e.author.trim().isNotEmpty && !sameAuthor(e.author, m.author)) m = null;
  // Clean name, weak cover: take Open Library's cover if it's the same book, but never rename.
  if (clean) {
    final mm = m;
    if (mm != null && mm.cover.isNotEmpty && Meta.similar(mm.title, e.title) && Meta.similar(e.title, mm.title)) {
      final u = e.copyWith(cover: mm.cover);
      Store.updateEbook(u);
      refreshApp();
      return u;
    }
    return e;
  }
  if (m != null && !Meta.differs(e.title, e.author, m) && weakCover && m.cover.isNotEmpty) {
    final u = e.copyWith(cover: m.cover);
    Store.updateEbook(u);
    refreshApp();
    if (!quiet) toast(context, 'Cover updated');
    return u;
  }
  if (m == null || !Meta.differs(e.title, e.author, m)) {
    if (!quiet) toast(context, m == null ? 'No match found in Open Library' : 'The name already matches Open Library');
    return e;
  }
  final found = m;
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Tidy up the name?'),
      content: Text('Open Library has this book as:\n\n${found.title}${found.author.isNotEmpty ? '\nby ${found.author}' : ''}'
          '\n\nYours is called:\n\n${e.title}${e.author.isNotEmpty ? '\nby ${e.author}' : ''}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep mine')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Use the clean name')),
      ],
    ),
  );
  if (yes != true) {
    // Kept their own name: still take the real cover for a PDF or comic when it's clearly the same book.
    if (weakCover && found.cover.isNotEmpty && Meta.similar(found.title, e.title) && Meta.similar(e.title, found.title)) {
      final u = e.copyWith(cover: found.cover);
      Store.updateEbook(u);
      refreshApp();
      return u;
    }
    return e;
  }
  final u = e.copyWith(title: found.title, author: found.author.isNotEmpty ? found.author : e.author, cover: (weakCover && found.cover.isNotEmpty) ? found.cover : e.cover);
  Store.updateEbook(u);
  refreshApp();
  return u;
}

// Runs an import or download, adds the book, offers a clean name, then opens it.
Future<void> addAndOpen(BuildContext context, Future<Ebook> Function() make, String busy) async {
  toast(context, busy);
  try {
    final book = await make();
    Store.addEbook(book);
    refreshApp();
    if (!context.mounted) return;
    toast(context, 'Added ${book.title}');
    final b = await offerCleanup(context, book);
    // Books without a cover of their own (or one Open Library couldn't find) get one from Apple's book search.
    Covers.fill(b).then((changed) {
      if (changed) refreshApp();
    }).catchError((_) {});
    if (context.mounted) await openReader(context, b);
  } catch (x) {
    if (context.mounted) toast(context, "Couldn't add it: ${x.toString().replaceFirst('Exception: ', '')}");
  }
}

// ---------- Home ----------

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class RowSpec {
  final String title, key;
  final Future<List<Item>> Function()? load;
  const RowSpec(this.title, this.key, [this.load]);
}

final Map<String, Future<List<Item>>> rowCache = {};

// Rows remembered on the phone: Home shows the last books it loaded right away, then refreshes quietly.
class RowStore {
  static List<Item>? get(String key) {
    final s = Store.p.getString('row_$key');
    if (s == null) return null;
    try {
      return [
        for (final o in (jsonDecode(s) as List).cast<Map<String, dynamic>>())
          if (o['a'] == true) Item.a(Book.fromJson((o['v'] as Map).cast<String, dynamic>())) else Item.e(Ebook.fromJson((o['v'] as Map).cast<String, dynamic>()))
      ];
    } catch (_) {
      return null;
    }
  }

  static void put(String key, List<Item> items) => Store.p.setString(
      'row_$key',
      jsonEncode([
        for (final i in items.take(30)) i.audio != null ? {'a': true, 'v': i.audio!.toJson()} : {'a': false, 'v': i.ebook!.toJson()}
      ]));
}

// Rows that failed or came back empty this session. They're left in place (so nothing jumps while you scroll)
// and only dropped the next time Home is opened or pulled to refresh.
final Set<String> deadRows = {};

List<RowSpec> homeRows() {
  final rows = <RowSpec>[const RowSpec('Continue reading', 'c:')];
  if (Store.apiKey.isNotEmpty) rows.add(const RowSpec('TorBox downloads', 'd:'));
  rows.addAll(const [RowSpec('Your collections', 'k:'), RowSpec('Your week', 's:'), RowSpec('Recently added', 'r:')]);
  // Seeds are real authors only: books from TorBox carry the placeholder "In your TorBox" until their real author is found.
  final authors = recentItems()
      .map((i) => i.author.trim())
      .where((a) => a.isNotEmpty && a != 'In your TorBox' && a.toLowerCase() != 'unknown')
      .toSet()
      .take(2);
  for (final a in authors) {
    rows.add(RowSpec('Because you read $a', 'e:author:', () async => (await appleFirst(() => AppleBooks.byAuthor(a), () => OL.byAuthor(a))).where(englishEdition).map(Item.e).toList()));
  }
  // Rows from addons you installed, in the order they are listed under Addons.
  for (final a in Addons.enabled()) {
    for (final c in a.catalogs) {
      rows.add(RowSpec(c.name, 'x:${a.id}:${c.type}:${c.id}', () async => (await Addons.catalog(a, c)).map((x) => Item.e(x.$2)).toList()));
    }
  }
  // Charts and genres come from Apple Books (fast, reliable); Open Library is only a backup.
  rows.add(RowSpec('Trending today', 'o:trending', () async => (await appleFirst(() => AppleBooks.chart(), () => OL.trending('daily'))).where(englishEdition).map(Item.e).toList()));
  rows.add(RowSpec('Top free books', 'o:monthly', () async => (await appleFirst(() => AppleBooks.chart(free: true), () => OL.trending('monthly'))).where(englishEdition).map(Item.e).toList()));
  const genres = [
    ('Fantasy', 10044, 'fantasy'),
    ('Science fiction', 10063, 'science_fiction'),
    ('Mysteries & thrillers', 9032, 'mystery_and_detective_stories'),
    ('Romance', 9003, 'romance'),
    ('Horror', 10048, 'horror'),
    ('Fiction & literature', 9031, 'fiction'),
    ('Kids & teens', 9010, 'young_adult_fiction'),
    ('Biography', 9008, 'biography'),
    ('Self-improvement', 10119, 'self-help'),
    ('Classics', 10042, 'classic_literature'),
    ('History', 9015, 'history'),
  ];
  for (final g in genres) {
    rows.add(RowSpec(g.$1, 'o:subject:${g.$3}', () async => (await appleFirst(() => AppleBooks.chart(genre: g.$2), () => OL.subject(g.$3))).where(englishEdition).map(Item.e).toList()));
  }
  rows.add(RowSpec('Free audiobooks (LibriVox)', 'a:', () async => (await IA.search('')).map(Item.a).toList()));
  rows.add(RowSpec('Mystery audiobooks', 'a:subject:mystery', () async => (await IA.search('', subject: 'mystery')).map(Item.a).toList()));
  rows.add(RowSpec('Sci-fi audiobooks', 'a:subject:science fiction', () async => (await IA.search('', subject: 'science fiction')).map(Item.a).toList()));
  if (Store.apiKey.isNotEmpty) {
    rows.add(RowSpec('In your TorBox', 't:', () async => torboxItems()));
  }
  final order = Store.homeOrder;
  if (order.isEmpty) return rows;
  int at(RowSpec r) => switch (order.indexOf(r.key)) { -1 => order.length, final i => i };
  return [
    for (var i = 0; i <= order.length; i++)
      for (final r in rows)
        if (at(r) == i) r,
  ];
}

Future<List<Item>> torboxItems() async {
  final key = Store.apiKey;
  final files = await TorBox.files(key, refresh: true);
  final items = <Item>[];
  final seen = <String>{};
  for (final f in files) {
    if (isAudio(f.name)) {
      final id = 'tbx:${f.kind}:${f.downloadId}';
      if (seen.add(id)) items.add(Item.a(Store.named(Book(id, f.downloadName, 'In your TorBox'))));
    } else {
      items.add(Item.e(Ebook(f.fileId + 1500000000, f.name.replaceAll(RegExp(r'\.[^.]+$'), ''), 'In your TorBox', '',
          'tbx:${f.kind}:${f.downloadId}:${f.fileId}')));
    }
  }
  // Look up covers for the first few.
  final withCovers = await Future.wait(items.take(12).map((i) async {
    final e = i.ebook;
    if (e == null) return i;
    try {
      final m = await Meta.lookup(e.title, maxQueries: 2).timeout(const Duration(seconds: 12));
      if (m != null && m.cover.isNotEmpty) return Item.e(e.copyWith(cover: m.cover));
    } catch (_) {}
    return i;
  }));
  return [...withCovers, ...items.skip(12)];
}

class _HomeScreenState extends State<HomeScreen> {
  Future<List<TbDownload>>? tb;
  Set<String> hide = {};
  DateTime _asked = DateTime.now();

  @override
  void initState() {
    super.initState();
    hide = {...deadRows};
    if (Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
    appChanged.addListener(_changed);
    shellTab.addListener(_back);
  }

  @override
  void dispose() {
    appChanged.removeListener(_changed);
    shellTab.removeListener(_back);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (tb == null && Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
    });
  }

  // Back on Home after a while: look at TorBox again.
  void _back() {
    if (!mounted || shellTab.value != 0 || Store.apiKey.isEmpty || DateTime.now().difference(_asked).inSeconds < 45) return;
    _asked = DateTime.now();
    setState(() => tb = TorBox.downloads(Store.apiKey, refresh: true));
  }

  Future<void> _reload() async {
    rowCache.clear();
    deadRows.clear();
    _asked = DateTime.now();
    setState(() {
      hide = {};
      if (Store.apiKey.isNotEmpty) tb = TorBox.downloads(Store.apiKey, refresh: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final hidden = Store.hiddenRows();
    final going = recentItems().where((i) => i.ebook == null ? !Stats.isFinished('a${i.audio!.id}') : Store.progress(i.ebook!.id) < 0.99).toList();
    final children = <Widget>[];
    if (!hidden.contains('c:')) children.add(going.isEmpty ? _welcome() : _Deck([for (final i in going.take(6)) _hero(i)], key: const ValueKey('deck')));
    for (final r in homeRows()) {
      if (hidden.contains(r.key) || hide.contains(r.title)) continue;
      if (r.key == 'c:') {
        // The first six are in the deck at the top.
        if (going.length > 6) children.addAll([sectionTitle('Also in progress'), coverRow(context, going.skip(6).take(15).toList(), note: readLabel, mark: false)]);
      } else if (r.key == 'k:') {
        children.add(_collections());
      } else if (r.key == 's:') {
        children.add(Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Pressable(onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StatsScreen())), child: homeStats())));
      } else if (r.key == 'r:') {
        final list = Store.ebooks()..sort((a, b) => Store.added(b.id).compareTo(Store.added(a.id)));
        if (list.isNotEmpty) children.addAll([sectionTitle(r.title, action: 'Library', onAction: () => goTab(context, 2, library: 0)), coverRow(context, list.take(15).map(Item.e).toList(), mark: false)]);
      } else if (r.key == 'd:') {
        children.add(_downloading());
      } else {
        children.add(KeyedSubtree(key: ValueKey('row:${r.title}'), child: _asyncRow(r)));
      }
    }
    // A big cache keeps rows that were built around, so scrolling back up doesn't rebuild and re-measure them.
    return RefreshIndicator(
        color: C.accent,
        backgroundColor: C.card,
        onRefresh: _reload,
        child: ListView(padding: EdgeInsets.only(bottom: 28 + MediaQuery.paddingOf(context).bottom), cacheExtent: 4000, physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()), children: children));
  }

  /// The book you're in the middle of, one tap from where you stopped.
  Widget _hero(Item i) {
    final e = i.ebook, b = i.audio;
    double frac;
    if (e != null) {
      frac = Store.progress(e.id);
    } else {
      final p = Store.audioProgress(b!.id), n = Store.chapterCount(b.id);
      frac = p == null || n == 0 ? 0 : (p.chapter / n);
    }
    final canRead = e != null && (e.isLocal || e.url.startsWith('http'));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Pressable(
        onTap: () => openItem(context, i),
        onLongPress: () => bookMenu(context, i),
        child: Container(
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(28), border: Border.all(color: C.stroke), color: C.panel),
          clipBehavior: Clip.antiAlias,
          child: Stack(children: [
            Positioned.fill(child: Opacity(opacity: 0.8, child: Backdrop(i.cover))),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                DecoratedBox(
                  decoration: const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(14)), boxShadow: [BoxShadow(color: Color(0x88000000), blurRadius: 22, offset: Offset(0, 10))]),
                  child: Cover(i.cover, width: 126, height: 190, radius: 14, audio: b != null),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(b != null ? 'KEEP LISTENING' : 'KEEP READING', style: const TextStyle(color: C.accent, fontSize: 11.5, fontWeight: FontWeight.w800, letterSpacing: 1.4)),
                    const SizedBox(height: 6),
                    Text(i.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 19, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
                    if (i.author.isNotEmpty && i.author != 'In your TorBox')
                      Padding(padding: const EdgeInsets.only(top: 3), child: Text(i.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 13.5))),
                    const SizedBox(height: 10),
                    bar(frac, C.accent),
                    const SizedBox(height: 5),
                    Text(readLabel(i), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.muted, fontSize: 12.5)),
                    const SizedBox(height: 10),
                    PillButton('Resume',
                        height: 42,
                        primary: true,
                        icon: b != null ? Icons.play_arrow : Icons.menu_book,
                        onTap: () => canRead ? openReader(context, e) : openItem(context, i)),
                  ]),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _welcome() => Panel(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('What will you read next?', style: TextStyle(color: C.text, fontSize: 21, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
          const SizedBox(height: 6),
          const Text('Find a book or audiobook, and the one you start will wait for you here.', style: TextStyle(color: C.muted, fontSize: 14, height: 1.4)),
          const SizedBox(height: 16),
          PillButton('Find a book', primary: true, icon: Icons.search, onTap: () => goTab(context, 1)),
        ]),
      );

  Widget _collections() {
    final books = Store.ebooks(), audio = Store.library();
    Widget tile(String name, int n, List<String> covers, int kind) => Expanded(
          child: Pressable(
            onTap: () => goTab(context, 2, library: kind),
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 14, 8, 14),
              decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(20), border: Border.all(color: C.stroke)),
              child: Column(children: [
                coverFan(covers, height: 92),
                const SizedBox(height: 10),
                Text(name, style: const TextStyle(color: C.text, fontSize: 16, fontWeight: FontWeight.w700)),
                Text('$n ${n == 1 ? 'title' : 'titles'}', style: const TextStyle(color: C.muted, fontSize: 13)),
              ]),
            ),
          ),
        );
    List<String> withCovers(Iterable<String> l) => l.where((c) => c.isNotEmpty).take(3).toList();
    return Column(children: [
      sectionTitle('Your collections'),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          tile('Books', books.length, withCovers(books.map((e) => e.cover)), 1),
          const SizedBox(width: 12),
          tile('Audiobooks', audio.length, withCovers(audio.map((b) => b.cover)), 2),
        ]),
      ),
    ]);
  }

  /// Only there while TorBox is fetching something; Downloads has the whole list.
  Widget _downloading() => FutureBuilder<List<TbDownload>>(
        future: tb,
        builder: (context, s) {
          final l = (s.data ?? const <TbDownload>[]).where((x) => !x.finished && !x.failed).toList();
          if (l.isEmpty) return const SizedBox.shrink();
          return Pressable(
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DownloadsPage())),
            child: Panel(
              margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Downloading ${l.length} ${l.length == 1 ? 'thing' : 'things'}', style: const TextStyle(color: C.text, fontSize: 15.5, fontWeight: FontWeight.w700))),
                  const Icon(Icons.chevron_right, color: C.muted),
                ]),
                for (final x in l.take(2)) downloadLine(x),
              ]),
            ),
          );
        },
      );

  Widget _asyncRow(RowSpec r) {
    final memo = '${r.key}|${r.title}'; // both author rows share a key, so include the title
    final cached = RowStore.get(memo);
    final f = rowCache.putIfAbsent(r.title, () => r.load!().timeout(const Duration(seconds: 12)).then((l) {
          if (l.isNotEmpty) RowStore.put(memo, l);
          return l;
        }));
    return FutureBuilder<List<Item>>(
      future: f,
      builder: (context, s) {
        final fresh = s.data;
        final items = (fresh != null && fresh.isNotEmpty) ? fresh : cached;
        if (items != null && items.isNotEmpty) {
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [sectionTitle(r.title), coverRow(context, items, mark: r.key != 't:')]);
        }
        final done = s.connectionState == ConnectionState.done;
        if (done) deadRows.add(r.title);
        // Same height as a full row whether loading or not, so the page never shifts under you.
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          sectionTitle(r.title),
          done
              ? SizedBox(
                  height: _rowHeight,
                  child: Center(
                    child: GestureDetector(
                      onTap: () => setState(() {
                        rowCache.remove(r.title);
                        deadRows.remove(r.title);
                      }),
                      child: const Text("Couldn't load this row right now. Tap to try again.", style: TextStyle(color: C.muted)),
                    ),
                  ),
                )
              : placeholderRow(),
        ]);
      },
    );
  }
}

/// Cards you swipe between, with a dot for each. The next one peeks in from the side.
class _Deck extends StatefulWidget {
  final List<Widget> cards;
  const _Deck(this.cards, {super.key});
  @override
  State<_Deck> createState() => _DeckState();
}

class _DeckState extends State<_Deck> {
  late final _page = PageController(viewportFraction: 0.93);
  int at = 0;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.cards.length;
    return Column(children: [
      SizedBox(
        height: 244,
        child: n == 1
            ? Padding(padding: const EdgeInsets.symmetric(horizontal: 11), child: widget.cards.first)
            : PageView(controller: _page, onPageChanged: (i) => setState(() => at = i), children: widget.cards),
      ),
      if (n > 1)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < n; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == at.clamp(0, n - 1) ? 20 : 6,
                height: 6,
                decoration: BoxDecoration(color: i == at.clamp(0, n - 1) ? C.accent : const Color(0xFF344052), borderRadius: BorderRadius.circular(3)),
              ),
          ]),
        ),
    ]);
  }
}

Widget downloadLine(TbDownload x) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(x.name.isEmpty ? 'Untitled download' : x.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14, fontWeight: FontWeight.w600))),
          const SizedBox(width: 10),
          Text(x.failed ? 'Failed' : '${(x.progress * 100).round()}%', style: TextStyle(color: x.failed ? C.red : C.blue, fontSize: 13, fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 7),
        if (!x.failed) bar(x.progress, C.blue),
        const SizedBox(height: 5),
        Text([if (!x.failed) x.state.isEmpty ? 'downloading' : x.state.split(' ').first, if (x.size > 0) sizeLabel(x.size)].join('  \u00b7  '), style: const TextStyle(color: C.muted, fontSize: 12.5)),
      ]),
    );

// ---------- Downloads ----------

/// What TorBox is fetching, what it has finished, and a way to send it a link.
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  List<TbDownload>? all;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    // Progress keeps moving while the page is open.
    timer = Timer.periodic(const Duration(seconds: 12), (_) {
      if (all?.any((x) => !x.finished && !x.failed) ?? false) _load();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (Store.apiKey.isEmpty) return;
    try {
      final l = await TorBox.downloads(Store.apiKey, refresh: true);
      if (mounted) {
        setState(() {
          all = l;
          error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = "Couldn't reach TorBox. Check your connection, or your key in the menu under TorBox.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = all?.where((x) => !x.finished).toList() ?? const <TbDownload>[];
    final done = all?.where((x) => x.finished).toList() ?? const <TbDownload>[];
    void add() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AddBooksScreen()));
    return glow(Scaffold(
        backgroundColor: Colors.transparent,
      appBar: AppBar(backgroundColor: Colors.transparent, actions: [IconButton(tooltip: 'Add a link', icon: const Icon(Icons.add_link), onPressed: add)]),
      body: RefreshIndicator(
        color: C.accent,
        backgroundColor: C.card,
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.only(bottom: 40), physics: const AlwaysScrollableScrollPhysics(), children: [
          const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16), child: Text('Downloads', style: TextStyle(color: C.text, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.8))),
          if (Store.apiKey.isEmpty)
            EmptyNote(Icons.cloud_off_outlined, 'TorBox isn\'t connected', 'Add your TorBox key to download books and audiobooks.',
                action: PillButton('Connect TorBox', primary: true, onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TorBoxSettings())).then((_) => _load())))
          else if (error != null && all == null)
            EmptyNote(Icons.cloud_off_outlined, 'No answer from TorBox', error!, action: PillButton('Try again', onTap: _load))
          else if (all == null)
            const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
          else ...[
            sectionTitle('Downloading now'),
            Panel(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (active.isEmpty) const Padding(padding: EdgeInsets.only(top: 12), child: Text('Nothing downloading right now.', style: TextStyle(color: C.muted))),
                for (final x in active) downloadLine(x),
              ]),
            ),
            if (done.isNotEmpty) ...[
              sectionTitle('Ready in TorBox', action: 'Open', onAction: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BookListPage(ListKind.torbox)))),
              for (final x in done.take(40))
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  leading: Container(
                      width: 36, height: 36, decoration: BoxDecoration(color: C.accentDim, borderRadius: BorderRadius.circular(11)), child: const Icon(Icons.check, color: C.accent, size: 19)),
                  title: Text(x.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                  subtitle: Text(sizeLabel(x.size), style: const TextStyle(color: C.muted, fontSize: 12.5)),
                ),
            ],
          ],
        ]),
      ),
    ));
  }
}

// ---------- pick a different cover ----------

/// Finds cover choices and lets the person pick one; null if none found or nothing picked.
Future<String?> pickCover(BuildContext context, String title, String author, {bool audio = false}) async {
  toast(context, 'Finding covers…');
  final options = await Covers.options(title, author, audio: audio);
  if (!context.mounted) return null;
  if (options.isEmpty) {
    toast(context, 'No other covers found for this book');
    return null;
  }
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.panel,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Pick a cover', style: TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          Expanded(
            child: GridView.count(
              crossAxisCount: 3,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 110 / 160,
              children: [
                for (final u in options) GestureDetector(onTap: () => Navigator.pop(ctx, u), child: Cover(u)),
              ],
            ),
          ),
        ]),
      ),
    ),
  );
}

Future<void> changeCover(BuildContext context, Ebook e) async {
  final pick = await pickCover(context, e.title, e.author);
  if (pick == null) return;
  final cur = Store.ebooks().where((x) => x.id == e.id).firstOrNull ?? e;
  Store.updateEbook(cur.copyWith(cover: pick));
  Store.p.setBool('covhand_${e.id}', true); // yours: nothing automatic replaces it
  refreshApp();
  if (context.mounted) toast(context, 'Cover changed');
}

Future<void> changeAudioCover(BuildContext context, Book b) async {
  final pick = await pickCover(context, b.title, b.author, audio: true);
  if (pick == null) return;
  Store.p.setString('acover_${b.id}', pick);
  refreshApp();
  if (context.mounted) toast(context, 'Cover changed');
}

// ---------- pages behind the Home tiles ----------

enum ListKind { device, reading, finished, audio, bookmarks, torbox }

class BookListPage extends StatelessWidget {
  final ListKind kind;
  const BookListPage(this.kind, {super.key});

  String get title => switch (kind) {
        ListKind.device => 'On this device',
        ListKind.reading => 'Reading',
        ListKind.finished => 'Books finished',
        ListKind.audio => 'Audiobooks',
        ListKind.bookmarks => 'Bookmarks',
        ListKind.torbox => 'TorBox',
      };

  String get empty => switch (kind) {
        ListKind.device => 'No ebooks on this phone yet.',
        ListKind.reading => "You're not partway through anything right now.",
        ListKind.finished => 'Nothing finished yet. Long-press a book and pick Mark as finished.',
        ListKind.audio => 'No audiobooks yet.',
        ListKind.bookmarks => 'No bookmarks yet. In a book, tap Bookmark at the top to save a page.',
        ListKind.torbox => 'Nothing from Bad Wolf in your TorBox yet.',
      };

  Future<List<(Item, String)>> _load() async {
    final ebooks = Store.ebooks();
    String pct(Ebook e) => Store.progress(e.id) > 0 ? readLabel(Item.e(e)) : 'Not started';
    switch (kind) {
      case ListKind.device:
        return [for (final e in ebooks.where((e) => e.isLocal)) (Item.e(e), e.author.isEmpty ? pct(e) : '${e.author}  ·  ${pct(e)}')];
      case ListKind.reading:
        final l = ebooks.where((e) => Store.progress(e.id) > 0 && Store.progress(e.id) < 0.99).toList()
          ..sort((a, b) => Store.lastRead(b.id).compareTo(Store.lastRead(a.id)));
        return [for (final e in l) (Item.e(e), pct(e))];
      case ListKind.finished:
        final out = <(Item, String)>[];
        final lib = Store.library();
        for (final k in Stats.finishedKeys()) {
          if (k.startsWith('e')) {
            final e = ebooks.where((x) => '${x.id}' == k.substring(1)).firstOrNull;
            if (e != null) out.add((Item.e(e), e.author.isEmpty ? 'Ebook' : e.author));
          } else if (k.startsWith('a')) {
            final b = lib.where((x) => x.id == k.substring(1)).firstOrNull;
            if (b != null) out.add((Item.a(b), b.author.isEmpty ? 'Audiobook' : '${b.author}  ·  Audiobook'));
          }
        }
        return out;
      case ListKind.audio:
        return [
          for (final b in Store.library())
            (Item.a(b), Store.audioProgress(b.id) == null ? 'Not started' : 'Chapter ${Store.audioProgress(b.id)!.chapter + 1}  ·  ${fmtMs(Store.audioProgress(b.id)!.positionMs)}')
        ];
      case ListKind.bookmarks:
        return [
          for (final e in ebooks)
            if (Store.bookmarks(e.id).isNotEmpty)
              (Item.e(e), '${Store.bookmarks(e.id).length} bookmark${Store.bookmarks(e.id).length == 1 ? '' : 's'}  ·  tap to see them')
        ];
      case ListKind.torbox:
        return [for (final i in await torboxItems()) (i, i.audio != null ? 'Audiobook in your TorBox' : 'Ebook in your TorBox')];
    }
  }

  @override
  Widget build(BuildContext context) => glow(Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(backgroundColor: Colors.transparent, title: Text(title)),
        body: ValueListenableBuilder<int>(
          valueListenable: appChanged,
          builder: (context, _, __) => FutureBuilder<List<(Item, String)>>(
            future: _load(),
            builder: (context, s) {
              if (s.hasError) return Center(child: Text("Couldn't load this list: ${s.error}", style: const TextStyle(color: C.muted)));
              final l = s.data;
              if (l == null) return const Center(child: CircularProgressIndicator());
              if (l.isEmpty) return Center(child: EmptyNote(Icons.auto_stories_outlined, 'Nothing here yet', empty));
              return ListView(children: [
                for (final (i, sub) in l)
                  kind == ListKind.bookmarks && i.ebook != null
                      ? InkWell(
                          onTap: () => openReader(context, i.ebook!, showBookmarks: true),
                          onLongPress: () => bookMenu(context, i),
                          child: IgnorePointer(child: listEntry(context, i, sub)),
                        )
                      : listEntry(context, i, sub),
              ]);
            },
          ),
        ),
      ));
}
