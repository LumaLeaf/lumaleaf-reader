import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lumaleaf_design/lumaleaf_design.dart';

import 'command.dart';

/// Opens the offline shortcut reference. The focus that was active before the
/// dialog opened is restored after it closes.
Future<void> showShortcutReference(
  BuildContext context, {
  required CommandRegistry registry,
  required CommandAvailability state,
  required InkColors colors,
  required bool motion,
}) async {
  final previous = FocusManager.instance.primaryFocus;
  await showDialog<void>(
    context: context,
    barrierColor: const Color(0x4611151e),
    animationStyle: motion ? null : AnimationStyle.noAnimation,
    builder: (_) => ShortcutReferenceDialog(
      registry: registry,
      state: state,
      colors: colors,
      motion: motion,
    ),
  );
  if (previous != null && previous.context != null) {
    previous.requestFocus();
  }
}

class ShortcutReferenceDialog extends StatefulWidget {
  const ShortcutReferenceDialog({
    super.key,
    required this.registry,
    required this.state,
    required this.colors,
    required this.motion,
  });

  final CommandRegistry registry;
  final CommandAvailability state;
  final InkColors colors;
  final bool motion;

  @override
  State<ShortcutReferenceDialog> createState() =>
      _ShortcutReferenceDialogState();
}

class _ShortcutReferenceDialogState extends State<ShortcutReferenceDialog> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _clear() {
    _search.clear();
    setState(() {});
    _focus.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_search.value.composing.isCollapsed == false) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_search.text.isNotEmpty) {
        _clear();
      } else {
        Navigator.of(context).pop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final media = MediaQuery.sizeOf(context);
    final width = math.min(620.0, media.width - 24);
    final height = math.min(560.0, media.height - 48);
    final matches = widget.registry.search(_search.text, widget.state);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _search,
      builder: (context, value, _) => PopScope(
        // Escape must reach the IME while text is being composed; do not let
        // the dialog route dismiss itself in that state.
        canPop: value.composing.isCollapsed,
        child: Dialog(
          backgroundColor: c.surface,
          elevation: 20,
          shadowColor: const Color(0x5512161c),
          shape: RoundedRectangleBorder(
            side: BorderSide(color: c.chromeLine),
            borderRadius: BorderRadius.circular(15),
          ),
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: _onKey,
            child: SizedBox(
              width: width,
              height: height,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 16, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '快捷键',
                            style: T.ui16.copyWith(
                              color: c.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭快捷键',
                          onPressed: () => Navigator.of(context).pop(),
                          constraints: const BoxConstraints.tightFor(
                            width: 32,
                            height: 32,
                          ),
                          padding: EdgeInsets.zero,
                          icon: Icon(Icons.close, size: 18, color: c.text),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 4, 22, 6),
                    child: TextField(
                      controller: _search,
                      focusNode: _focus,
                      autofocus: true,
                      style: T.ui13.copyWith(color: c.text),
                      cursorColor: c.accent,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索命令、按键或英文名称',
                        hintStyle: T.ui13.copyWith(color: c.textSecondary),
                        prefixIcon: Icon(
                          Icons.search,
                          size: 17,
                          color: c.textSecondary,
                        ),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清除搜索',
                                onPressed: _clear,
                                icon: Icon(
                                  Icons.close,
                                  size: 16,
                                  color: c.textSecondary,
                                ),
                              ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(7),
                          borderSide: BorderSide(color: c.chromeLine),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(7),
                          borderSide: BorderSide(color: c.accent),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
                    child: SizedBox(
                      width: double.infinity,
                      child: Text(
                        '输入中文或英文关键词；Esc 先清空搜索，再关闭速查。',
                        style: T.ui11.copyWith(
                          color: c.textSecondary,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
                  Divider(height: 1, color: c.chromeLine),
                  Expanded(
                    child: matches.isEmpty ? _empty(c) : _results(c, matches),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _empty(InkColors c) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 10,
        children: [
          Icon(Icons.search_off, size: 30, color: c.textSecondary),
          Text(
            _search.text.trim().isEmpty ? '这里还没有可用的命令' : '没有匹配的命令',
            style: T.ui14.copyWith(color: c.text, fontWeight: FontWeight.w600),
          ),
          if (_search.text.isNotEmpty)
            TextButton(
              onPressed: _clear,
              child: Text('清除搜索', style: T.ui13.copyWith(color: c.accent)),
            ),
        ],
      ),
    ),
  );

  Widget _results(InkColors c, List<ReaderCommand> matches) {
    final rows = <Widget>[];
    CommandGroup? group;
    final byId = {for (final command in matches) command.id: command};
    for (final command in widget.registry.commands) {
      final match = byId[command.id];
      if (match == null) continue;
      if (group != command.group) {
        group = command.group;
        rows.add(
          Padding(
            padding: EdgeInsets.fromLTRB(22, rows.isEmpty ? 12 : 16, 22, 4),
            child: Text(
              command.group.label,
              style: T.ui11.copyWith(
                color: c.textSecondary,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
              ),
            ),
          ),
        );
      }
      rows.add(_row(c, command));
    }
    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        ),
      ),
    );
  }

  Widget _row(InkColors c, ReaderCommand command) {
    final reason = command.reason(widget.state);
    final keys = Wrap(
      spacing: 5,
      runSpacing: 4,
      children: [
        for (final shortcut in command.shortcuts)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: c.chrome,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: c.chromeLine),
            ),
            child: Text(
              shortcut.label,
              style: T.ui11.copyWith(
                color: c.text,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 3,
      children: [
        Text(
          command.title,
          style: T.ui13.copyWith(
            color: reason == null ? c.text : c.textSecondary,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (reason != null)
          Text(reason, style: T.ui11.copyWith(color: c.textSecondary)),
        if (command.mouseHint != null)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.mouse_outlined, size: 13, color: c.textSecondary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  command.mouseHint!,
                  style: T.ui11.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
      ],
    );
    final stacked =
        MediaQuery.textScalerOf(context).scale(1) > 1.4 ||
        MediaQuery.sizeOf(context).width < 460;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 7),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [details, if (command.shortcuts.isNotEmpty) keys],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: details),
                if (command.shortcuts.isNotEmpty) ...[
                  const SizedBox(width: 16),
                  keys,
                ],
              ],
            ),
    );
  }
}
