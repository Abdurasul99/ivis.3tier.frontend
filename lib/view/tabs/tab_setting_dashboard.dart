// 설정 → 대시보드 관리: switch dashboard toolbar items off and on again.
// Saved in this browser only (DashboardWidgetsController); the dashboard applies a change at once.

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../i18n/app_locale.dart';
import '../../viewmodel/controller/dashboard_widgets_controller.dart';
import '../../viewmodel/controller/locale_controller.dart';

const Color _textMain = Color(0xFF222222);
const Color _textSub = Color(0xFF6B7280);
const Color _accent = Color(0xFF005FB8);
const Color _border = Color(0xFFE0E0E0);

class TabSettingDashboard extends StatelessWidget {
  const TabSettingDashboard({super.key});

  String _title(DashboardWidget w) {
    switch (w) {
      case DashboardWidget.vehicle:
        return t('차량');
      case DashboardWidget.infra:
        return t('인프라');
      case DashboardWidget.map:
        return t('지도');
      case DashboardWidget.objects3D:
        return t('3D 객체');
      case DashboardWidget.objectsStatus:
        return t('객체 현황');
    }
  }

  String _description(DashboardWidget w) {
    switch (w) {
      case DashboardWidget.vehicle:
        return t('상단의 차량 버튼');
      case DashboardWidget.infra:
        return t('상단의 인프라 버튼');
      case DashboardWidget.map:
        return t('지도 버튼, 지도 위치 선택, 지도 화면');
      case DashboardWidget.objects3D:
        return t('3D 객체 버튼, 지도 마커의 3D 미리보기와 3D 패널');
      case DashboardWidget.objectsStatus:
        return t('객체 현황 버튼과 패널');
    }
  }

  @override
  Widget build(BuildContext context) {
    // rebuilt on a language change too (the settings tab keeps this page)
    if (!Get.isRegistered<LocaleController>()) return _page();
    return GetBuilder<LocaleController>(builder: (_) => _page());
  }

  Widget _page() {
    // Fixed-width form like the profile page: scrolls when the pane is small.
    return GetBuilder<DashboardWidgetsController>(
      builder: (DashboardWidgetsController widgets) => Align(
        alignment: Alignment.topLeft,
        child: SingleChildScrollView(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: 620,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(60, 40, 60, 40),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(t('대시보드 관리'), style: _style(20, FontWeight.w700, _textMain)),
                    const SizedBox(height: 8),
                    Text(
                      t('대시보드 상단에서 사용하지 않는 기능을 끄거나 다시 켭니다. 이 브라우저에만 저장됩니다.'),
                      style: _style(13, FontWeight.w400, _textSub),
                    ),
                    const SizedBox(height: 24),
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: _border),
                      ),
                      child: Column(
                        children: <Widget>[
                          for (final DashboardWidget w in DashboardWidget.values) ...<Widget>[
                            if (w != DashboardWidget.values.first) const Divider(height: 1, color: _border),
                            _row(widgets, w),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      t('차량과 인프라 버튼을 모두 끄면 대시보드는 지금 보고 있는 데이터를 계속 표시합니다.'),
                      style: _style(12, FontWeight.w400, _textSub),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: <Widget>[
                        _bulkButton(t('모두 켜기'), widgets.anyHidden ? widgets.showAll : null),
                        const SizedBox(width: 10),
                        _bulkButton(t('모두 끄기'), widgets.allHidden ? null : widgets.hideAll),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Turns every item on or off at once; greyed out when there is nothing to change.
  Widget _bulkButton(String label, VoidCallback? onPressed) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: _accent,
        side: BorderSide(color: onPressed != null ? _accent : _border),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Text(label, style: _style(14, FontWeight.w600, null)),
    );
  }

  Widget _row(DashboardWidgetsController widgets, DashboardWidget w) {
    final bool shown = widgets.isShown(w);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(_title(w), style: _style(15, FontWeight.w600, _textMain)),
                const SizedBox(height: 3),
                Text(_description(w), style: _style(12, FontWeight.w400, _textSub)),
              ],
            ),
          ),
          Switch(
            key: ValueKey<String>('dashboard-widget-${w.name}'),
            value: shown,
            activeColor: Colors.white,
            activeTrackColor: _accent,
            onChanged: (bool on) => widgets.setShown(w, on),
          ),
        ],
      ),
    );
  }

  static TextStyle _style(double size, FontWeight weight, Color? color) => TextStyle(
        fontSize: size,
        fontFamily: 'pretendard',
        fontWeight: weight,
        color: color,
      );
}
