import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// One 4x5 colour matrix for brightness, night tint and grayscale, so all
/// three cost a single per-page filter, like brightness alone did. Null
/// means no filter at all (the default).
List<double>? readerColorMatrix({required double brightness,
    double warmth = 0, bool grayscale = false}) {
  final b = brightness.clamp(0.0, 100.0) / 100, w = warmth.clamp(0.0, 100.0) / 100;
  if (b >= 1 && w <= 0 && !grayscale) return null;
  // Warm tint: red stays, green dims a little, blue a lot.
  final gains = [b, b * (1 - .2 * w), b * (1 - .6 * w)];
  const luma = [.2126, .7152, .0722];
  return [
    for (var row = 0; row < 3; row++) ...[
      for (var col = 0; col < 3; col++)
        gains[row] * (grayscale ? luma[col] : (row == col ? 1.0 : 0.0)),
      0, 0,
    ],
    0, 0, 0, 1, 0,
  ];
}

/// How the reader lays out pages. Stored per app as its [name].
enum ReaderMode {
  webtoon('Лента (вебтун)'),
  pagedLtr('По страницам → (слева направо)'),
  pagedRtl('По страницам ← (справа налево, манга)');
  const ReaderMode(this.label);
  final String label;
  bool get paged => this != webtoon;
  static ReaderMode parse(String? name) =>
      values.firstWhere((m) => m.name == name, orElse: () => webtoon);
}

/// Volume down reads forward, volume up goes back.
int? readerVolumeKeyStep(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.audioVolumeDown ? 1
    : key == LogicalKeyboardKey.audioVolumeUp ? -1 : null;

/// Keeps the screen on while any reader wants it. Counted, because a
/// replacement reader opens before the previous one is disposed.
class ReaderScreenAwake {
  ReaderScreenAwake._();
  /// Handled by MainActivity (written by scripts/prepare_android.py).
  static const channel = MethodChannel('senreader/screen');
  static int _holders = 0;
  static void hold() { if (_holders++ == 0) _set(true); }
  static void release() {
    if (_holders == 0) return;
    if (--_holders == 0) _set(false);
  }
  static void _set(bool on) => unawaited(
      channel.invokeMethod<void>('keepOn', on).catchError((Object _) {}));
}

/// Pinch and double-tap zoom over the reader list. At 1x one-finger drags
/// stay with the list exactly as before; zoomed, the list still scrolls
/// vertically (its drags are scaled by the transform) and sideways drags pan.
/// Only the transform changes, so list positions and progress are untouched.
///
/// For one page of the paged mode: [onZoomChanged] reports crossing 1x, and
/// [onEdgeSwipe] gets -1/+1 (screen left/right) when a zoomed page, already
/// panned to that edge, is swiped on past it.
class ReaderZoom extends StatefulWidget {
  const ReaderZoom({super.key, required this.child,
    this.onZoomChanged, this.onEdgeSwipe});
  final Widget child;
  final ValueChanged<bool>? onZoomChanged;
  final ValueChanged<int>? onEdgeSwipe;
  @override State<ReaderZoom> createState() => _ReaderZoomState();
}

class _ReaderZoomState extends State<ReaderZoom> {
  static const _maxScale = 4.0;
  final _transform = ValueNotifier<Matrix4>(Matrix4.identity());
  double _scale = 1, _startScale = 1;
  Offset _offset = Offset.zero, _focalContent = Offset.zero, _doubleTapAt = Offset.zero;
  Offset _startOffset = Offset.zero, _startFocal = Offset.zero, _lastFocal = Offset.zero;
  bool _pinched = false;

  void _apply(double scale, Offset offset) {
    final size = context.size ?? Size.zero;
    final wasZoomed = _scale > 1;
    _scale = scale <= 1.01 ? 1 : scale.clamp(1.0, _maxScale).toDouble();
    if (wasZoomed != _scale > 1) widget.onZoomChanged?.call(_scale > 1);
    // Content always covers the viewport: no empty edges.
    _offset = Offset(offset.dx.clamp(size.width * (1 - _scale), 0.0).toDouble(),
      offset.dy.clamp(size.height * (1 - _scale), 0.0).toDouble());
    _transform.value = Matrix4.diagonal3Values(_scale, _scale, 1)
      ..setTranslationRaw(_offset.dx, _offset.dy, 0);
  }

  /// A one-finger swipe that started with the zoomed page already at an
  /// edge, and went on past it by an eighth of the screen.
  void _edgeSwipe() {
    final width = context.size?.width ?? 0;
    final dx = _lastFocal.dx - _startFocal.dx;
    if (widget.onEdgeSwipe == null || _pinched || _startScale <= 1 ||
        dx.abs() < width / 8) {
      return;
    }
    if (dx > 0 && _startOffset.dx >= -.5) widget.onEdgeSwipe!(-1);
    if (dx < 0 && _startOffset.dx <= width * (1 - _scale) + .5) widget.onEdgeSwipe!(1);
  }

  @override void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override Widget build(BuildContext context) => RawGestureDetector(gestures: {
    _PinchRecognizer: GestureRecognizerFactoryWithHandlers<_PinchRecognizer>(
      () => _PinchRecognizer(() => _scale > 1), (r) => r
        ..onStart = (d) {
          _startScale = _scale;
          _focalContent = (d.localFocalPoint - _offset) / _scale;
          _startOffset = _offset;
          _startFocal = _lastFocal = d.localFocalPoint;
          _pinched = d.pointerCount > 1;
        }
        ..onUpdate = (d) {
          _pinched |= d.pointerCount > 1;
          _lastFocal = d.localFocalPoint;
          final scale = (_startScale * d.scale).clamp(1.0, _maxScale).toDouble();
          _apply(scale, d.localFocalPoint - _focalContent * scale);
        }
        ..onEnd = (_) => _edgeSwipe()),
    DoubleTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
      DoubleTapGestureRecognizer.new, (r) => r
        ..onDoubleTapDown = (d) { _doubleTapAt = d.localPosition; }
        // 2x keeps the tapped point under the finger: offset = p - 2p.
        ..onDoubleTap = () => _scale > 1 ? _apply(1, Offset.zero) : _apply(2, -_doubleTapAt)),
  }, child: ValueListenableBuilder<Matrix4>(valueListenable: _transform,
    // Identity paints without a layer; the child subtree is never rebuilt.
    builder: (context, matrix, child) => Transform(
      key: const Key('reader-zoom'), transform: matrix, child: child),
    child: widget.child));
}

/// Wins at once when a second finger lands, so a pinch beats the list's
/// vertical drag. At 1x it gives up a lone finger within touch slop, before
/// the list would claim it, so plain scrolling is unchanged.
class _PinchRecognizer extends ScaleGestureRecognizer {
  _PinchRecognizer(this._zoomed);
  final bool Function() _zoomed;
  final Map<int, Offset> _downAt = {};
  bool _won = false;

  @override void handleEvent(PointerEvent event) {
    if (event is PointerDownEvent) _downAt[event.pointer] = event.position;
    if (!_won && event is PointerMoveEvent && pointerCount == 1 && !_zoomed() &&
        (event.position - (_downAt[event.pointer] ?? event.position)).distance > kTouchSlop) {
      resolve(GestureDisposition.rejected);
      return;
    }
    super.handleEvent(event);
    if (event is PointerDownEvent && pointerCount >= 2) resolve(GestureDisposition.accepted);
    if (event is PointerUpEvent || event is PointerCancelEvent) _downAt.remove(event.pointer);
  }

  @override void acceptGesture(int pointer) {
    _won = true;
    super.acceptGesture(pointer);
  }

  @override void didStopTrackingLastPointer(int pointer) {
    _won = false;
    _downAt.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}
