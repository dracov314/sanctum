// Parchment character-sheet building blocks, shared by every character sheet
// (Fuzion, Session Room, the campaign sheet). sheet_kit re-exports this file.

import 'package:flutter/material.dart';
import 'chrome.dart';

// ── Parchment sheet shared widgets ──────────────────────────────────────────

/// Wood-rod cap for the top/bottom edge of a parchment sheet.
Widget parchRod({required bool top}) => Container(
      height: 16,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: const [kRodLight, kRodDark, kRodLight],
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            stops: top ? const [0, 0.55, 1] : const [0, 0.45, 1]),
        borderRadius: BorderRadius.circular(8),
      ),
    );

/// One boxed stat row (Characteristics/Derived/Initiative) — ink-wash fill,
/// hairline border, label left in accent red, value right in ink.
Widget parchStatBox(String label, String value, {double labelSize = 11, double valueSize = 14, double vPad = 4}) => Container(
      margin: const EdgeInsets.only(bottom: 2),
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: vPad),
      decoration: BoxDecoration(color: kParchWash, border: Border.all(color: kParchLine), borderRadius: BorderRadius.circular(4)),
      child: Row(children: [
        Expanded(child: Text(label, style: TextStyle(fontSize: labelSize, fontWeight: FontWeight.w700, color: kAccent))),
        Text(value, style: TextStyle(fontSize: valueSize, fontWeight: FontWeight.w700, color: kInk)),
      ]),
    );

/// PERSONALITY/VALUES/APPEARANCE-style header block — label + newline-
/// separated bullet lines, omitted entirely when empty.
Widget parchBioBlock(String label, String? text, {required double minWidth}) {
  final lines = (text ?? '').split('\n').where((l) => l.trim().isNotEmpty).toList();
  if (lines.isEmpty) return const SizedBox.shrink();
  return ConstrainedBox(
    constraints: BoxConstraints(minWidth: minWidth),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kAccent, letterSpacing: 0.4)),
      const SizedBox(height: 3),
      for (final l in lines) Text(l, style: const TextStyle(fontSize: 13, color: kInk)),
    ]),
  );
}

/// Section title for Skills/Weapons/Talents & Perks/Complications/Powers &
/// Abilities on the parchment sheet — bold accent + letterspacing, with an
/// optional smaller usage hint appended after an em dash.
Widget parchFieldTitle(String label, {String? hint}) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: RichText(text: TextSpan(children: [
        TextSpan(text: label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kAccent, letterSpacing: 0.5)),
        if (hint != null)
          TextSpan(text: ' — $hint', style: const TextStyle(fontSize: 10, fontWeight: FontWeight.normal, color: kInkMuted)),
      ])),
    );

/// Sub-title one level below a [parchFieldTitle] (e.g. "Zoan Forms" nested
/// under Powers & Abilities) — smaller, italic, muted.
Widget parchSubFieldTitle(String label, {String? hint}) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: RichText(text: TextSpan(children: [
        TextSpan(text: label, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w600,
            fontStyle: FontStyle.italic, color: kInkMuted, letterSpacing: 0.3)),
        if (hint != null)
          TextSpan(text: ' — $hint', style: const TextStyle(fontSize: 9, fontWeight: FontWeight.normal,
              fontStyle: FontStyle.italic, color: kInkMuted)),
      ])),
    );

/// Splits [items] round-robin into two side-by-side columns (even indices
/// left, odd right) when the container is at least [twoColMin] wide;
/// otherwise stacks them in one column so nothing gets squeezed into an
/// unreadable sliver. Callers whose rows carry prose (power abilities) pass a
/// larger [twoColMin] than the default so a narrow card stays single-column.
Widget parchTwoCol(List<Widget> items, {double twoColMin = 240}) {
  if (items.length < 2) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: items);
  }
  return LayoutBuilder(builder: (context, cons) {
    if (cons.maxWidth < twoColMin) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: items);
    }
    final left = <Widget>[], right = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      (i.isEven ? left : right).add(items[i]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: left)),
      const SizedBox(width: 8),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: right)),
    ]);
  });
}

/// HITS/STUN-style labeled progress bar with a centered "left / max" readout.
///
/// [actions] (when non-null) puts tappable buttons on the label line, right-
/// aligned after the label — pass `const []` for a bar that has no action but
/// must still line up vertically with sibling bars that do. Left null, the
/// label is a plain caption (the standalone character sheet's bars).
Widget parchBar(String label, int max, int left, Color color, {List<Widget>? actions}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (actions == null)
          Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kAccent))
        else
          SizedBox(
            width: double.infinity,
            height: 22,
            child: Row(children: [
              Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kAccent)),
              const SizedBox(width: 4),
              // Actions shrink to fit narrow bars instead of overflowing the next one.
              Expanded(child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final a in actions) Padding(padding: const EdgeInsets.only(left: 4), child: a),
                ]),
              )),
            ]),
          ),
        const SizedBox(height: 2),
        Container(
          width: double.infinity,
          height: 28,
          decoration: BoxDecoration(color: kParchWashStrong, border: Border.all(color: kParchLine), borderRadius: BorderRadius.circular(5)),
          child: Stack(children: [
            FractionallySizedBox(widthFactor: max > 0 ? (left / max).clamp(0.0, 1.0) : 0,
                child: Container(decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)))),
            Positioned.fill(child: Center(child: Text('$left / $max',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white,
                    shadows: [Shadow(color: Color(0x80000000), blurRadius: 2, offset: Offset(0, 1))])))),
          ]),
        ),
      ],
    );

/// Pill button for the bar actions (Take Damage, Spend Endurance, Rest, Spend
/// Luck, Reset). [subdued] is the muted style for Rest / Reset.
Widget parchActionChip(String label, VoidCallback onTap,
    {Color color = kInk, bool subdued = false, String? tooltip}) {
  final fg = subdued ? kInkMuted : color;
  Widget chip = Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: subdued ? kParchWash : kParchWashStrong,
          border: Border.all(color: subdued ? kParchLine : fg.withValues(alpha: 0.5)),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(label,
            style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: fg)),
      ),
    ),
  );
  return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
}

/// Icon-only sibling of [parchActionChip] for the low-frequency recovery
/// actions (Rest / Reset) — keeps them on the bar's label line without eating
/// the width a second text pill would.
Widget parchActionIcon(IconData icon, VoidCallback onTap, {String? tooltip}) {
  final Widget btn = Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: kParchWash,
          border: Border.all(color: kParchLine),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(icon, size: 13, color: kInkMuted),
      ),
    ),
  );
  return tooltip == null ? btn : Tooltip(message: tooltip, child: btn);
}

/// Editable sibling of [parchStatBox]: same box, with the value as an inline
/// text field. Read-only (plain [parchStatBox]) when [enabled] is false.
Widget parchStatField(String label, TextEditingController controller,
    {bool enabled = true, ValueChanged<String>? onChanged,
    double labelSize = 11, double valueSize = 14, double vPad = 4, double valueWidth = 56}) {
  if (!enabled) return parchStatBox(label, controller.text, labelSize: labelSize, valueSize: valueSize, vPad: vPad);
  return Container(
    margin: const EdgeInsets.only(bottom: 2),
    padding: EdgeInsets.symmetric(horizontal: 8, vertical: vPad),
    decoration: BoxDecoration(color: kParchWash, border: Border.all(color: kParchLine), borderRadius: BorderRadius.circular(4)),
    child: Row(children: [
      Expanded(child: Text(label, style: TextStyle(fontSize: labelSize, fontWeight: FontWeight.w700, color: kAccent))),
      SizedBox(
        width: valueWidth,
        child: TextField(
          controller: controller,
          onChanged: onChanged,
          textAlign: TextAlign.right,
          cursorColor: kInk,
          style: TextStyle(fontSize: valueSize, fontWeight: FontWeight.w700, color: kInk),
          decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.zero,
              hintText: '—', hintStyle: TextStyle(color: kInkMuted)),
        ),
      ),
    ]),
  );
}

/// A top-aligned Row, or on phones the same children stacked: Expanded and
/// fixed-width boxes go full width, horizontal gaps become vertical ones.
Widget rowOrColumn(bool stack, List<Widget> children) {
  if (!stack) return Row(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    for (final c in children)
      if (c is Expanded)
        c.child
      else if (c is SizedBox && c.child == null && c.width != null && c.height == null)
        SizedBox(height: c.width! < 14 ? 10 : 14)
      else if (c is SizedBox && c.child != null && c.width != null)
        c.child!
      else
        c,
  ]);
}

/// Vitals bars: one row, or two rows of two on phones.
Widget barsRow(bool stack, List<Widget> children) {
  if (!stack) return Row(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  final bars = [for (final c in children) if (c is Expanded) c.child];
  return Column(children: [
    for (var i = 0; i < bars.length; i += 2) ...[
      if (i > 0) const SizedBox(height: 10),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: bars[i]),
        const SizedBox(width: 10),
        Expanded(child: i + 1 < bars.length ? bars[i + 1] : const SizedBox.shrink()),
      ]),
    ],
  ]);
}
