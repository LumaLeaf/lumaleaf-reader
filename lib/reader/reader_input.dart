import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Wheel targets accumulate during a burst, but reversing direction starts
/// from the visible position, so a long tail never fights the user.
class _WheelAxis {
  double? _target;
  int _revision = 0;

  void stop(ScrollController controller) {
    if (_target == null) return;
    _target = null;
    _revision++;
    if (controller.hasClients) controller.jumpTo(controller.offset);
  }

  void move(ScrollController controller, double delta, {required bool smooth}) {
    if (delta == 0 || !controller.hasClients) return;
    final position = controller.position;
    if (!position.hasContentDimensions) return;
    final current = position.pixels;
    final remaining = (_target ?? current) - current;
    final base = smooth && remaining * delta > 0
        ? current + remaining
        : current;
    final end = (base + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (!smooth || (end - current).abs() < 1) {
      stop(controller);
      if (end != current) controller.jumpTo(end);
      return;
    }
    if (_target == end) return;
    final revision = ++_revision;
    _target = end;
    unawaited(
      controller
          .animateTo(
            end,
            duration: const Duration(milliseconds: 145),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
            if (revision == _revision) _target = null;
          }),
    );
  }
}

/// Document-only input. A translucent hit target wins the wheel event ahead
/// of nested Scrollables, while native trackpad gestures and scrollbar drags
/// still reach the scroll views below it.
class ReaderInput extends StatefulWidget {
  const ReaderInput({
    super.key,
    required this.vertical,
    required this.horizontal,
    required this.hand,
    required this.onZoom,
    required this.onFocus,
    required this.child,
    this.onTurn,
  });

  final ScrollController vertical;
  final ScrollController horizontal;
  final bool hand;
  final ValueChanged<PointerScrollEvent> onZoom;
  final VoidCallback onFocus;
  final ValueChanged<int>? onTurn;
  final Widget child;

  @override
  State<ReaderInput> createState() => _ReaderInputState();
}

class _ReaderInputState extends State<ReaderInput> {
  final _x = _WheelAxis();
  final _y = _WheelAxis();
  int? _drag;
  bool _middle = false;

  @override
  void didUpdateWidget(ReaderInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vertical != widget.vertical ||
        oldWidget.horizontal != widget.horizontal ||
        (!widget.hand && !_middle)) {
      _drag = null;
    }
  }

  void _stop() {
    _x.stop(widget.horizontal);
    _y.stop(widget.vertical);
  }

  void _signal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final keyboard = HardwareKeyboard.instance;
    final zoom = keyboard.isControlPressed && event.scrollDelta.dy != 0;
    final sideways = keyboard.isShiftPressed && event.scrollDelta.dx == 0;
    final delta = sideways
        ? Offset(event.scrollDelta.dy, 0)
        : event.scrollDelta;
    final smooth =
        event.kind == PointerDeviceKind.mouse &&
        !MediaQuery.disableAnimationsOf(context) &&
        delta.distance >= 12;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted) return;
      if (zoom) {
        _stop();
        widget.onZoom(event);
        return;
      }
      final vertical = widget.vertical;
      if (widget.onTurn != null && vertical.hasClients && delta.dy.abs() >= 4) {
        final down = delta.dy > 0;
        final pos = vertical.position;
        if ((down ? pos.extentAfter : pos.extentBefore) <= 0) {
          _stop();
          widget.onTurn!(down ? 1 : -1);
          return;
        }
      }
      _x.move(widget.horizontal, delta.dx, smooth: smooth);
      _y.move(vertical, delta.dy, smooth: smooth);
    });
  }

  void _down(PointerDownEvent event) {
    if (_drag != null) return;
    _stop();
    widget.onFocus();
    if (event.kind != PointerDeviceKind.mouse) return;
    final middle = event.buttons == kMiddleMouseButton;
    if (!middle && (!widget.hand || event.buttons != kPrimaryMouseButton)) {
      return;
    }
    final size = context.size!;
    if (event.localPosition.dx >= size.width - 12 ||
        event.localPosition.dy >= size.height - 12) {
      return;
    }
    setState(() {
      _middle = middle;
      _drag = event.pointer;
    });
  }

  void _move(PointerMoveEvent event) {
    if (_drag != event.pointer) return;
    _x.move(widget.horizontal, -event.delta.dx, smooth: false);
    _y.move(widget.vertical, -event.delta.dy, smooth: false);
  }

  void _end(PointerEvent event) {
    if (_drag == event.pointer) setState(() => _drag = null);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: _drag != null
          ? SystemMouseCursors.grabbing
          : widget.hand
          ? SystemMouseCursors.grab
          : MouseCursor.defer,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          Listener(
            behavior: HitTestBehavior.translucent,
            onPointerSignal: _signal,
            onPointerDown: _down,
            onPointerMove: _move,
            onPointerUp: _end,
            onPointerCancel: _end,
            onPointerPanZoomStart: (_) => _stop(),
          ),
        ],
      ),
    );
  }
}
