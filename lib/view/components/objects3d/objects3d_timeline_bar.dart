// The timeline under the vehicle 3D view: pick a day in the calendar (only days with data can be
// picked), see in the day strip the hours the vehicle drove, and play its recorded movement.
// A tap or a drag on the strip moves to that time; the playhead is the dark line.

import 'dart:math' as math;

import 'package:calendar_date_picker2/calendar_date_picker2.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../i18n/app_locale.dart';
import 'infra_replay_controller.dart' show InfraDay;
import 'vehicle_replay.dart';
import 'vehicle_replay_controller.dart';

const Color _accent = Color(0xFF005CB2);
const Color _textMain = Color(0xFF1F2933);
const Color _textSub = Color(0xFF6B7280);
const Color _border = Color(0xFFE0E0E0);
const int _dayMs = 24 * 3600 * 1000;

class Objects3DTimelineBar extends StatefulWidget {
  const Objects3DTimelineBar({super.key, required this.controller});

  final Objects3DReplay controller;

  @override
  State<Objects3DTimelineBar> createState() => _Objects3DTimelineBarState();
}

class _Objects3DTimelineBarState extends State<Objects3DTimelineBar> {
  // where a drag on the day strip is (0..1), before the seek on release
  double? _dragFrac;

  Objects3DReplay get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _openNewestDay();
  }

  @override
  void didUpdateWidget(Objects3DTimelineBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) _openNewestDay();
  }

  // The calendar is loaded once; the newest day with data opens by itself.
  Future<void> _openNewestDay() async {
    final Objects3DReplay c = _c;
    if (c.days.isEmpty && !c.loadingDays) await c.loadDays();
    if (!mounted || !identical(c, _c)) return;
    if (c.day == null && c.days.isNotEmpty) await c.selectDay(c.days.first.date);
  }

  VehicleOperationDay? get _dayInfo {
    final DateTime? d = _c.day;
    if (d == null) return null;
    for (final VehicleOperationDay x in _c.days) {
      if (DateUtils.isSameDay(x.date, d)) return x;
    }
    return null;
  }

  Future<void> _pickDay(Offset anchor) async {
    if (_c.days.isEmpty) return;
    final DateTime first = _c.days.last.date;
    final DateTime last = _c.days.first.date;
    const double w = 320;
    const double h = 370;
    final Size scr = MediaQuery.of(context).size;
    final double left = (anchor.dx - w / 2).clamp(8.0, math.max(8.0, scr.width - w - 8));
    double top = anchor.dy - h - 10; // above the bar
    if (top < 8) top = 8;
    final List<DateTime?>? picked = await showDialog<List<DateTime?>>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (BuildContext ctx) => Stack(
        children: <Widget>[
          Positioned(
            left: left,
            top: top,
            child: Material(
              elevation: 10,
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: w,
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: CalendarDatePicker2(
                    config: CalendarDatePicker2Config(
                      calendarType: CalendarDatePicker2Type.single,
                      firstDate: first,
                      lastDate: last,
                      currentDate: _c.day ?? last,
                      // only days with a record can be picked
                      selectableDayPredicate: (DateTime d) => _c.hasData(d),
                      selectedDayHighlightColor: _accent,
                      dayTextStyle: const TextStyle(fontSize: 13, color: _accent, fontWeight: FontWeight.w700),
                      disabledDayTextStyle: const TextStyle(fontSize: 13, color: Color(0xFFBDBDBD)),
                      selectedDayTextStyle:
                          const TextStyle(fontSize: 13, color: Colors.white, fontWeight: FontWeight.w700),
                      todayTextStyle: const TextStyle(fontSize: 13, color: _textMain),
                      weekdayLabelTextStyle:
                          const TextStyle(fontSize: 12, color: Color(0xFF9E9E9E), fontWeight: FontWeight.w500),
                      controlsTextStyle: const TextStyle(fontSize: 14, color: _textMain, fontWeight: FontWeight.w600),
                      lastMonthIcon: const Icon(Icons.chevron_left, color: Color(0xFF424242)),
                      nextMonthIcon: const Icon(Icons.chevron_right, color: Color(0xFF424242)),
                    ),
                    value: <DateTime?>[_c.day],
                    onValueChanged: (List<DateTime?> dates) {
                      if (dates.isNotEmpty && dates.first != null) Navigator.of(ctx).pop(dates);
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    final DateTime? d = (picked == null || picked.isEmpty) ? null : picked.first;
    if (d != null && mounted) await _c.selectDay(d);
  }

  void _seekBy(int ms) {
    final int? t = _c.playheadMs;
    if (t == null || _c.day == null) return;
    _c.seek(t + ms);
  }

  void _seekFrac(double frac) {
    if (_c.day == null) return;
    _c.seek(_c.dayStartMs + (frac.clamp(0.0, 1.0) * (_dayMs - 1)).round());
  }

  String _statusText() {
    if (_c.loadingDays) return t('기록을 불러오는 중…');
    if (_c.daysFailed) return t('기록을 불러오지 못했습니다. 잠시 후 다시 시도합니다.');
    if (_c.days.isEmpty) return t('기록이 없습니다');
    if (_c.loadingDay || _c.buffering) return t('기록을 불러오는 중…');
    if (_c.failed) return t('기록을 불러오지 못했습니다. 잠시 후 다시 시도합니다.');
    if (_c.ended) return t('이 날의 기록 끝');
    final int? gap = _c.lastSkippedGapMs;
    if (gap != null && gap >= 60000) {
      final int min = (gap / 60000).round();
      return l10n('$min분 동안 기록 없음 · 건너뜀', 'No record for $min min · skipped');
    }
    return '';
  }

  // a vehicle day: its driving minutes; an infra day has no such figure (nothing shown)
  String _dayNote(VehicleOperationDay d) {
    if (d is! InfraDay) return l10n('${d.operationMin.round()}분', '${d.operationMin.round()} min');
    return '';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (BuildContext context, _) {
        final VehicleOperationDay? info = _dayInfo;
        final int? t0 = _c.playheadMs;
        final String time = t0 == null ? '--:--:--' : DateFormat('HH:mm:ss').format(kstWallClock(t0));
        final String dateText = _c.day == null
            ? t('날짜 선택')
            : '${DateFormat('yyyy-MM-dd').format(_c.day!)}'
                '${info == null || _dayNote(info).isEmpty ? '' : ' · ${_dayNote(info)}'}';
        final bool canPlay = t0 != null && !_c.ended;
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: _border)),
          ),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // the day and the time of the playhead
              Row(
                children: <Widget>[
                  Flexible(
                    child: Builder(
                      builder: (BuildContext bctx) => OutlinedButton.icon(
                        key: const ValueKey<String>('timeline-date'),
                        onPressed: _c.days.isEmpty
                            ? null
                            : () {
                                final RenderBox box = bctx.findRenderObject()! as RenderBox;
                                _pickDay(box.localToGlobal(box.size.topCenter(Offset.zero)));
                              },
                        icon: const Icon(Icons.calendar_month_rounded, size: 16),
                        label: Text(dateText, overflow: TextOverflow.ellipsis, style: _style(12.5, FontWeight.w600, null)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _accent,
                          side: const BorderSide(color: Color(0xFFBBDEFB)),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(time, style: _style(16, FontWeight.w700, _textMain)),
                ],
              ),
              const SizedBox(height: 4),
              // play controls, speeds and what is going on
              Row(
                children: <Widget>[
                  IconButton(
                    key: const ValueKey<String>('timeline-back10'),
                    tooltip: t('10초 뒤로'),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _seekBy(-10000) : null,
                    icon: const Icon(Icons.replay_10_rounded, size: 20),
                  ),
                  IconButton.filled(
                    key: const ValueKey<String>('timeline-play'),
                    tooltip: _c.playing ? t('일시정지') : t('재생'),
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(backgroundColor: _accent),
                    onPressed: canPlay ? () => _c.playing ? _c.pause() : _c.play() : null,
                    icon: Icon(_c.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, color: Colors.white),
                  ),
                  IconButton(
                    key: const ValueKey<String>('timeline-fwd10'),
                    tooltip: t('10초 앞으로'),
                    visualDensity: VisualDensity.compact,
                    onPressed: canPlay ? () => _seekBy(10000) : null,
                    icon: const Icon(Icons.forward_10_rounded, size: 20),
                  ),
                  const SizedBox(width: 4),
                  for (final int s in kReplaySpeeds) _speedChip(s),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _statusText(),
                      overflow: TextOverflow.ellipsis,
                      style: _style(11.5, FontWeight.w500, _textSub),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _dayStrip(),
            ],
          ),
        );
      },
    );
  }

  Widget _speedChip(int s) {
    final bool allowed = _c.speeds.contains(s);
    final bool selected = _c.speed == s;
    final Widget chip = InkWell(
      key: ValueKey<String>('timeline-speed-$s'),
      onTap: allowed ? () => _c.setSpeed(s) : null,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? _accent : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? _accent : const Color(0xFFD0D7E2)),
        ),
        child: Text(
          '$s×',
          style: _style(11.5, FontWeight.w700, selected ? Colors.white : (allowed ? _textMain : const Color(0xFFBDBDBD))),
        ),
      ),
    );
    if (allowed) return chip;
    // a record that carries many objects in every row would be heavy for the server at speed
    return Tooltip(message: t('서버 부하를 줄이기 위해 제한됩니다'), child: chip);
  }

  Widget _dayStrip() {
    final int? t0 = _c.playheadMs;
    final double? playFrac = (t0 == null || _c.day == null) ? null : (t0 - _c.dayStartMs) / _dayMs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            double frac(double dx) => (dx / box.maxWidth).clamp(0.0, 1.0);
            return GestureDetector(
              key: const ValueKey<String>('timeline-day-strip'),
              behavior: HitTestBehavior.opaque,
              onTapUp: (TapUpDetails d) => _seekFrac(frac(d.localPosition.dx)),
              onHorizontalDragUpdate: (DragUpdateDetails d) => setState(() => _dragFrac = frac(d.localPosition.dx)),
              onHorizontalDragEnd: (_) {
                final double? f = _dragFrac;
                setState(() => _dragFrac = null);
                if (f != null) _seekFrac(f);
              },
              child: CustomPaint(
                size: Size(box.maxWidth, 34),
                painter: _DayStripPainter(counts: _c.hourCounts, playFrac: _dragFrac ?? playFrac),
              ),
            );
          },
        ),
        const SizedBox(height: 2),
        Row(
          children: <Widget>[
            for (int h = 0; h < 24; h += 3)
              Expanded(
                flex: 3,
                child: Text(h.toString().padLeft(2, '0'), style: _style(10, FontWeight.w500, _textSub)),
              ),
          ],
        ),
      ],
    );
  }

  static TextStyle _style(double size, FontWeight weight, Color? color) => TextStyle(
        fontSize: size,
        fontFamily: 'pretendard',
        fontWeight: weight,
        color: color,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );
}

/// 24 hour columns: a bar for each hour with records (height ~ log of its packets), a dashed
/// hint for hours still loading, and the playhead line.
class _DayStripPainter extends CustomPainter {
  _DayStripPainter({required this.counts, required this.playFrac});

  final List<int?> counts;
  final double? playFrac;

  @override
  void paint(Canvas canvas, Size size) {
    final RRect bg = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6));
    canvas.drawRRect(bg, Paint()..color = const Color(0xFFF3F6FA));
    final double colW = size.width / 24;
    final int maxC = counts.fold<int>(0, (int m, int? c) => math.max(m, c ?? 0));
    final Paint bar = Paint()..color = const Color(0xFF64B5F6);
    final Paint pending = Paint()..color = const Color(0xFFE3E8EF);
    for (int h = 0; h < 24; h++) {
      final int? c = h < counts.length ? counts[h] : null;
      final double x = h * colW;
      if (c == null) {
        canvas.drawRect(Rect.fromLTWH(x + 2, size.height - 6, colW - 4, 3), pending);
      } else if (c > 0 && maxC > 0) {
        final double f = 0.3 + 0.7 * math.log(1 + c) / math.log(1 + maxC);
        final double hgt = (size.height - 6) * f;
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(x + 1.5, size.height - 3 - hgt, colW - 3, hgt), const Radius.circular(2)),
          bar,
        );
      }
      if (h % 3 == 0 && h > 0) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), Paint()..color = const Color(0xFFDCE3EC));
      }
    }
    final double? f = playFrac;
    if (f != null) {
      final double x = (f.clamp(0.0, 1.0)) * size.width;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), Paint()
        ..color = const Color(0xFF0D47A1)
        ..strokeWidth = 2);
    }
  }

  @override
  bool shouldRepaint(_DayStripPainter old) => old.playFrac != playFrac || !identical(old.counts, counts);
}
