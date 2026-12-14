import 'dart:io';

import 'package:flutter/material.dart';

import 'data.dart';

// Bumped whenever books or progress change, so every tab redraws.
final appChanged = ValueNotifier<int>(0);
void refreshApp() => appChanged.value++;

class C {
  static const bg = Color(0xFF0B0F17);
  static const card = Color(0xFF1C2433);
  static const panel = Color(0xFF131A26);
  static const stroke = Color(0xFF24324A);
  static const accent = Color(0xFF34D399);
  static const blue = Color(0xFF60A5FA);
  static const muted = Color(0xFF94A3B8);
  static const amber = Color(0xFFF59E0B);
  static const purple = Color(0xFFC084FC);
  static const pink = Color(0xFFF472B6);
  static const red = Color(0xFFF87171);
}

ThemeData appTheme() => ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: C.bg,
      colorScheme: const ColorScheme.dark(primary: C.accent, secondary: C.blue, surface: C.panel),
      appBarTheme: const AppBarTheme(backgroundColor: C.bg, elevation: 0, foregroundColor: Colors.white),
      sliderTheme: const SliderThemeData(activeTrackColor: C.accent, thumbColor: C.accent),
      useMaterial3: true,
    );

// Shows a cover from the web or from the app's own folder, with a plain card when there is none.
class Cover extends StatelessWidget {
  final String src;
  final double width, height;
  final double radius;
  /// An audiobook: a small headphones badge sits in the bottom corner.
  final bool audio;
  const Cover(this.src, {super.key, this.width = 110, this.height = 160, this.radius = 12, this.audio = false});

  @override
  Widget build(BuildContext context) {
    Widget img;
    final blank = Container(color: C.card);
    // Decode covers at the size they're shown, not full size: much less work for big lists of results.
    final cw = (width * MediaQuery.devicePixelRatioOf(context)).round();
    if (src.startsWith('http')) {
      img = Image.network(src, fit: BoxFit.cover, cacheWidth: cw, gaplessPlayback: true, errorBuilder: (_, __, ___) => blank);
    } else if (src.startsWith('file:')) {
      img = Image.file(File(Store.path(src.substring(5))), fit: BoxFit.cover, cacheWidth: cw, errorBuilder: (_, __, ___) => blank);
    } else {
      img = blank;
    }
    final box = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius), border: Border.all(color: C.stroke)),
      clipBehavior: Clip.antiAlias,
      child: img,
    );
    if (!audio) return box;
    final size = width < 80 ? 18.0 : (width < 150 ? 24.0 : 30.0);
    return Stack(children: [
      box,
      Positioned(
        bottom: 4,
        left: 4,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: const Color(0xCC000000), shape: BoxShape.circle, border: Border.all(color: C.accent, width: 1.5)),
          child: Icon(Icons.headphones, size: size * 0.62, color: C.accent),
        ),
      ),
    ]);
  }
}

class PillButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool primary;
  const PillButton(this.label, {super.key, required this.onTap, this.primary = false});

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 46,
        child: ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: primary ? C.accent : C.card,
            foregroundColor: primary ? Colors.black : Colors.white,
            shape: const StadiumBorder(),
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          onPressed: onTap,
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      );
}

class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets margin;
  const Panel({super.key, required this.child, this.margin = const EdgeInsets.fromLTRB(12, 12, 12, 0)});

  @override
  Widget build(BuildContext context) => Container(
        margin: margin,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
        child: child,
      );
}

Widget sectionTitle(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Text(t, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
    );

Widget bar(double frac, Color color) => ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: LinearProgressIndicator(value: frac.clamp(0.0, 1.0).toDouble(), minHeight: 6, color: color, backgroundColor: const Color(0xFF263248)),
    );

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
}
