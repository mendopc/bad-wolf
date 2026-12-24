import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'covers.dart';
import 'data.dart';

/// Fewer effects, to use less power: set above the whole app, read by the pieces that draw them.
class Lite extends InheritedWidget {
  final bool on;
  const Lite({super.key, required this.on, required super.child});
  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<Lite>()?.on ?? false;
  @override
  bool updateShouldNotify(Lite old) => old.on != on;
}

// Bumped whenever books or progress change, so every tab redraws.
final appChanged = ValueNotifier<int>(0);
void refreshApp() => appChanged.value++;

/// The tab that's showing: 0 Home, 1 Search, 2 Library.
final shellTab = ValueNotifier<int>(0);

/// Is the music part of the app showing?
final inMusic = ValueNotifier<bool>(false);

/// What Library shows: 0 everything, 1 books, 2 audiobooks.
final libraryKind = ValueNotifier<int>(0);

/// Goes to a tab from anywhere, closing whatever pages are open on top of it.
void goTab(BuildContext context, int tab, {int? library}) {
  if (library != null) libraryKind.value = library;
  shellTab.value = tab;
  inMusic.value = false;
  Navigator.of(context).popUntil((r) => r.isFirst);
}

class C {
  static const bg = Color(0xFF07090D);
  static const panel = Color(0xFF10141B);
  static const card = Color(0xFF1A202A);
  static const stroke = Color(0xFF1F2733);
  static const accent = Color(0xFF34D399);
  static const accentDim = Color(0xFF11291F);
  static const text = Color(0xFFF2F5F8);
  static const blue = Color(0xFF60A5FA);
  static const muted = Color(0xFF93A0B2);
  static const amber = Color(0xFFF5B84B);
  static const purple = Color(0xFFC084FC);
  static const pink = Color(0xFFF472B6);
  static const teal = Color(0xFF2DD4BF);
  static const red = Color(0xFFF87171);

  /// The main buttons and anything that's switched on.
  static const go = LinearGradient(colors: [Color(0xFF4BE3A8), Color(0xFF1FC7B6)], begin: Alignment.topLeft, end: Alignment.bottomRight);
}

/// Android's Material text styles add space between letters, which looks loose next to everything else on an iPhone.
TextTheme _tight(TextTheme t) {
  TextStyle z(TextStyle? s) => (s ?? const TextStyle()).copyWith(letterSpacing: 0);
  return TextTheme(
    displayLarge: z(t.displayLarge), displayMedium: z(t.displayMedium), displaySmall: z(t.displaySmall), //
    headlineLarge: z(t.headlineLarge), headlineMedium: z(t.headlineMedium), headlineSmall: z(t.headlineSmall),
    titleLarge: z(t.titleLarge), titleMedium: z(t.titleMedium), titleSmall: z(t.titleSmall),
    bodyLarge: z(t.bodyLarge), bodyMedium: z(t.bodyMedium), bodySmall: z(t.bodySmall),
    labelLarge: z(t.labelLarge), labelMedium: z(t.labelMedium), labelSmall: z(t.labelSmall),
  );
}

ThemeData appTheme() {
  const r = BorderRadius.all(Radius.circular(14));
  OutlineInputBorder line(Color c) => OutlineInputBorder(borderRadius: r, borderSide: BorderSide(color: c));
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    scaffoldBackgroundColor: C.bg,
    splashFactory: InkSparkle.splashFactory,
    colorScheme: const ColorScheme.dark(
        primary: C.accent, onPrimary: Colors.black, secondary: C.blue, surface: C.panel, onSurface: C.text, outline: C.stroke),
    appBarTheme: const AppBarTheme(
        backgroundColor: C.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        foregroundColor: C.text,
        titleTextStyle: TextStyle(color: C.text, fontSize: 17, fontWeight: FontWeight.w600)),
    sliderTheme: const SliderThemeData(
        activeTrackColor: C.accent, thumbColor: C.text, inactiveTrackColor: C.card, trackHeight: 4, overlayColor: Color(0x2234D399)),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.black : C.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.accent : C.card),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? C.accent : C.stroke),
    ),
    chipTheme: const ChipThemeData(
        backgroundColor: C.card, side: BorderSide(color: C.stroke), shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12)))),
    inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: C.panel,
        hintStyle: const TextStyle(color: C.muted),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: line(C.stroke),
        enabledBorder: line(C.stroke),
        focusedBorder: line(C.accent)),
    dialogTheme: const DialogThemeData(
        backgroundColor: C.panel, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(22)))),
    bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: C.panel,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24)))),
    popupMenuTheme: const PopupMenuThemeData(
        color: C.card, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: r, side: BorderSide(color: C.stroke))),
    snackBarTheme: const SnackBarThemeData(
        backgroundColor: C.card, contentTextStyle: TextStyle(color: C.text), shape: RoundedRectangleBorder(borderRadius: r, side: BorderSide(color: C.stroke))),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: C.accent, linearTrackColor: C.card),
    dividerTheme: const DividerThemeData(color: C.stroke, space: 1, thickness: 1),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: C.accent)),
  );
  return base.copyWith(textTheme: _tight(base.textTheme));
}

// Shows a cover from the web or from the app's own folder, with a plain card when there is none.
class Cover extends StatefulWidget {
  final String src;
  final double width, height;
  final double radius;

  /// An audiobook: a small headphones badge sits in the bottom corner.
  final bool audio;

  /// What the blank card shows when there is no picture.
  final IconData? blank;
  const Cover(this.src, {super.key, this.width = 110, this.height = 160, this.radius = 12, this.audio = false, this.blank});
  @override
  State<Cover> createState() => _CoverState();
}

class _CoverState extends State<Cover> {
  String get src => widget.src;
  double get width => widget.width;
  double get height => widget.height;
  double get radius => widget.radius;
  bool get audio => widget.audio;
  File? _file;

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void didUpdateWidget(Cover old) {
    super.didUpdateWidget(old);
    if (old.src != src) _find();
  }

  void _find() {
    _file = src.startsWith('http') ? CoverFiles.have(src) : null;
    if (_file != null || !src.startsWith('http')) return;
    final want = src;
    CoverFiles.get(want).then((f) {
      if (mounted && want == src && f != null) setState(() => _file = f);
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget img;
    final blank = Container(
      decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF202834), Color(0xFF151A22)], begin: Alignment.topLeft, end: Alignment.bottomRight)),
      child: Center(child: Icon(widget.blank ?? (audio ? Icons.headphones_outlined : Icons.menu_book_outlined), color: const Color(0xFF3B4757), size: (width * 0.34).clamp(14, 60).toDouble())),
    );
    // Decode covers at the size they're shown, not full size: much less work for big lists of results.
    final cw = (width * MediaQuery.devicePixelRatioOf(context)).round();
    // Covers fade in over the blank card instead of popping in.
    final lite = Lite.of(context);
    Widget fade(BuildContext _, Widget child, int? frame, bool now) => now || (lite && frame != null)
        ? child
        : Stack(fit: StackFit.expand, children: [
            blank,
            AnimatedOpacity(opacity: frame == null ? 0 : 1, duration: const Duration(milliseconds: 220), curve: Curves.easeOut, child: child),
          ]);
    if (src.startsWith('http')) {
      final f = _file;
      img = f == null ? blank : Image.file(f, fit: BoxFit.cover, cacheWidth: cw, gaplessPlayback: true, frameBuilder: fade, errorBuilder: (_, __, ___) => blank);
    } else if (src.startsWith('file:')) {
      img = Image.file(File(Store.path(src.substring(5))), fit: BoxFit.cover, cacheWidth: cw, frameBuilder: fade, errorBuilder: (_, __, ___) => blank);
    } else {
      img = blank;
    }
    final box = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius), color: C.card),
      foregroundDecoration: BoxDecoration(borderRadius: BorderRadius.circular(radius), border: Border.all(color: const Color(0x18FFFFFF))),
      clipBehavior: Clip.antiAlias,
      child: img,
    );
    if (!audio) return box;
    final size = width < 80 ? 18.0 : (width < 150 ? 24.0 : 30.0);
    return Stack(children: [
      box,
      Positioned(
        bottom: 5,
        left: 5,
        child: Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(color: Color(0xD9000000), shape: BoxShape.circle),
          child: Icon(Icons.headphones, size: size * 0.6, color: C.accent),
        ),
      ),
    ]);
  }
}

/// Shrinks a touch while pressed, so covers and cards feel like buttons.
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap, onLongPress;
  const Pressable({super.key, required this.child, this.onTap, this.onLongPress});
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;
  void _set(bool v) {
    if (mounted && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onTapDown: (_) => _set(true),
        onTapUp: (_) => _set(false),
        onTapCancel: () => _set(false),
        child: AnimatedScale(scale: _down && !Lite.of(context) ? 0.965 : 1, duration: const Duration(milliseconds: 110), curve: Curves.easeOut, child: widget.child),
      );
}

/// The app's button: a filled gradient for the main thing to do, a quiet card for everything else.
class PillButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool primary;
  final IconData? icon;
  final double height;
  const PillButton(this.label, {super.key, required this.onTap, this.primary = false, this.icon, this.height = 50});

  @override
  Widget build(BuildContext context) {
    final fg = primary ? const Color(0xFF04130D) : C.text;
    final r = BorderRadius.circular(height * 0.32);
    return Semantics(
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          height: height,
          decoration: BoxDecoration(borderRadius: r, gradient: primary ? C.go : null, color: primary ? null : C.card, border: primary ? null : Border.all(color: C.stroke)),
          child: InkWell(
            borderRadius: r,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                if (icon != null) ...[Icon(icon, size: 19, color: fg), const SizedBox(width: 8)],
                Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w700))),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A square icon button with the same look as the cards.
class IconBox extends StatelessWidget {
  final IconData icon;
  final String tip;
  final VoidCallback? onTap;
  final Color color;
  final int badge;
  const IconBox(this.icon, {super.key, required this.tip, this.onTap, this.color = C.text, this.badge = 0});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tip,
        child: Material(
          color: C.panel,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13), side: const BorderSide(color: C.stroke)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Stack(alignment: Alignment.center, children: [
                Icon(icon, color: color, size: 22),
                if (badge > 0)
                  Positioned(
                    top: 5,
                    right: 5,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 16),
                      height: 16,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(color: C.accent, borderRadius: BorderRadius.circular(8)),
                      child: Text('$badge', style: const TextStyle(color: Colors.black, fontSize: 10, fontWeight: FontWeight.bold)),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      );
}

/// Two or three choices side by side with a sliding highlight.
class Segments extends StatelessWidget {
  final List<String> names;
  final List<IconData>? icons;
  final int picked;
  final ValueChanged<int> onPick;

  /// Which choices are still being looked up: they show a small spinner after their name.
  final List<bool>? busy;
  const Segments(this.names, this.picked, this.onPick, {super.key, this.icons, this.busy});

  @override
  Widget build(BuildContext context) => Container(
        height: 46,
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: C.stroke)),
        // Every layer fills the height, so labels sit in the middle.
        child: Stack(fit: StackFit.expand, children: [
          AnimatedAlign(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            alignment: Alignment(names.length < 2 ? 0 : -1 + 2 * picked / (names.length - 1), 0),
            child: FractionallySizedBox(
              widthFactor: 1 / names.length,
              heightFactor: 1,
              child: DecoratedBox(
                  decoration: BoxDecoration(
                      color: const Color(0xFF232C39), borderRadius: BorderRadius.circular(12), boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 8, offset: Offset(0, 2))])),
            ),
          ),
          Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < names.length; i++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: i == picked,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (i != picked) HapticFeedback.selectionClick();
                      onPick(i);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        if (icons != null) ...[Icon(icons![i], size: 17, color: i == picked ? C.accent : C.muted), const SizedBox(width: 6)],
                        Flexible(
                          child: Text(names[i],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: i == picked ? C.text : C.muted, fontWeight: FontWeight.w600, fontSize: 14)),
                        ),
                        if (busy != null && busy![i])
                          Padding(
                              padding: const EdgeInsets.only(left: 7),
                              child: SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.8, color: i == picked ? C.accent : C.muted))),
                      ]),
                    ),
                  ),
                ),
              ),
          ]),
        ]),
      );
}

/// Grey boxes that shimmer while something loads (they stay still when the phone asks for less motion).
class Shimmer extends StatefulWidget {
  final Widget child;
  const Shimmer({super.key, required this.child});
  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) || Lite.of(context)) {
      c.stop();
    } else if (!c.isAnimating) {
      c.repeat();
    }
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context) || Lite.of(context)
      ? widget.child
      : AnimatedBuilder(
          animation: c,
          child: widget.child,
          builder: (_, child) => ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment(-2.4 + 4 * c.value, -0.2),
              end: Alignment(-1.0 + 4 * c.value, 0.2),
              colors: const [Color(0x00FFFFFF), Color(0x22FFFFFF), Color(0x00FFFFFF)],
            ).createShader(r),
            child: child,
          ),
        );
}

/// A soft wash of colour behind the top of a tab.
class Aurora extends StatelessWidget {
  const Aurora({super.key});
  @override
  Widget build(BuildContext context) => Lite.of(context) ? const SizedBox.shrink() : const IgnorePointer(
        child: SizedBox(
          height: 380,
          width: double.infinity,
          child: DecoratedBox(
            decoration: BoxDecoration(gradient: RadialGradient(center: Alignment(-0.9, -1.1), radius: 1.25, colors: [Color(0x3334D399), Color(0x0034D399)])),
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: RadialGradient(center: Alignment(1.1, -1.0), radius: 1.15, colors: [Color(0x334F6BFF), Color(0x004F6BFF)])),
              // Fades into the page, so there's no line where the colour ends.
              child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x0007090D), C.bg], stops: [0.35, 1]))),
            ),
          ),
        ),
      );
}

/// A page with the tabs' soft colours behind its top. The scaffold given has to be see-through.
Widget glow(Widget scaffold) => ColoredBox(color: C.bg, child: Stack(fit: StackFit.expand, children: [const Align(alignment: Alignment.topCenter, child: Aurora()), scaffold]));

/// For a bar over a picture at the top of a page: see-through there, solid as soon as the page moves under it.
final overPicture = WidgetStateColor.resolveWith((s) => s.contains(WidgetState.scrolledUnder) ? C.bg : const Color(0x0007090D));

/// A small rounded tile with an icon in it.
Widget iconTile(IconData icon, Color color, {double size = 34}) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(size * 0.3)),
      child: Icon(icon, size: size * 0.56, color: color),
    );

/// A chip that filters or sorts: filled when it's on.
Widget pickChip(String label, bool on, VoidCallback onTap, {IconData? icon}) => Semantics(
      button: true,
      selected: on,
      child: Material(
        color: on ? C.accent : C.panel,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13), side: BorderSide(color: on ? C.accent : C.stroke)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 16, color: on ? Colors.black : C.muted), const SizedBox(width: 6)],
              Text(label, style: TextStyle(color: on ? Colors.black : C.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      ),
    );

/// A row of chips that scrolls sideways.
Widget chipRow(List<Widget> chips, {EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 16)}) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(children: [
        for (var i = 0; i < chips.length; i++) ...[if (i > 0) const SizedBox(width: 8), chips[i]],
      ]),
    );

/// A small coloured label.
Widget tag(String label, {Color bg = C.card, Color fg = C.text, IconData? icon}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(7)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 13, color: fg), const SizedBox(width: 4)],
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 11.5, fontWeight: FontWeight.w600))),
      ]),
    );

class Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsets margin, padding;
  const Panel({super.key, required this.child, this.margin = const EdgeInsets.fromLTRB(16, 12, 16, 0), this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) => Container(
        margin: margin,
        padding: padding,
        decoration: BoxDecoration(color: C.panel, borderRadius: BorderRadius.circular(18), border: Border.all(color: C.stroke)),
        child: child,
      );
}

Widget sectionTitle(String t, {String? action, VoidCallback? onAction}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 26, 16, 10),
      child: Row(children: [
        Expanded(child: Text(t, style: const TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: -0.3))),
        if (action != null)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onAction,
            child: Padding(
                padding: const EdgeInsets.only(left: 12, top: 4, bottom: 4),
                child: Text(action, style: const TextStyle(color: C.accent, fontSize: 14, fontWeight: FontWeight.w600))),
          ),
      ]),
    );

Widget bar(double frac, Color color, {double height = 5}) => ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: LinearProgressIndicator(value: frac.clamp(0.0, 1.0).toDouble(), minHeight: height, color: color, backgroundColor: const Color(0xFF263040)),
    );

/// The cover, blurred and darkened, behind the top of a page.
class Backdrop extends StatelessWidget {
  final String cover;
  final double height;
  const Backdrop(this.cover, {super.key, this.height = 420});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: Stack(fit: StackFit.expand, children: [
            if (cover.isNotEmpty && !Lite.of(context))
              RepaintBoundary(
                child: ClipRect(
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 36, sigmaY: 36, tileMode: TileMode.clamp),
                    // Decoded tiny: it's blurred anyway, and this keeps the page quick to open.
                    child: FittedBox(fit: BoxFit.cover, child: Cover(cover, width: 60, height: 88, radius: 0)),
                  ),
                ),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0x880A0C10), Color(0xCC0A0C10), C.bg], stops: [0, 0.55, 1]),
              ),
            ),
          ]),
        ),
      );
}

/// Nothing here yet: an icon, a line saying so, and what to do about it.
class EmptyNote extends StatelessWidget {
  final IconData icon;
  final String title, text;
  final Widget? action;
  const EmptyNote(this.icon, this.title, this.text, {super.key, this.action});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(36, 48, 36, 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: C.panel, shape: BoxShape.circle, border: Border.all(color: C.stroke)),
              child: Icon(icon, color: C.accent, size: 28)),
          const SizedBox(height: 16),
          Text(title, textAlign: TextAlign.center, style: const TextStyle(color: C.text, fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: C.muted, fontSize: 14, height: 1.4)),
          if (action != null) ...[const SizedBox(height: 18), action!],
        ]),
      );
}

/// The grab handle at the top of a bottom sheet, with an optional title.
Widget sheetHead(String title) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Center(
          child: Container(
              margin: const EdgeInsets.only(top: 10), width: 38, height: 4, decoration: BoxDecoration(color: const Color(0xFF3A4555), borderRadius: BorderRadius.circular(2)))),
      if (title.isNotEmpty)
        Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
            child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.text, fontSize: 19, fontWeight: FontWeight.w700))),
    ]);

void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating));
}
