// The 3D view takes mouse input only while Flutter's hit test puts the mouse on the view itself:
// a popup above it (here shaped like the notification panel) must turn the input off, also when
// it opens under a mouse that does not move.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ivis/view/components/objects3d/objects3d_pointer_region.dart';

void main() {
  late List<bool> calls;
  late StateSetter setPopup;
  late bool popup;

  // 800 x 600: the view fills x 0-600, the popup (like the bell panel: top 10, right 80,
  // 370 wide) covers x 350-720, y 10-310.
  Widget app() {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          setPopup = setState;
          return Stack(
            children: <Widget>[
              Positioned(
                left: 0,
                top: 0,
                width: 600,
                height: 600,
                child: Objects3DPointerRegion(
                  onChanged: calls.add,
                  child: const ColoredBox(color: Color(0xFF808080)),
                ),
              ),
              if (popup)
                Positioned(
                  top: 10,
                  right: 80,
                  child: Container(
                    width: 370,
                    height: 300,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  setUp(() {
    calls = <bool>[];
    popup = false;
  });

  Future<TestGesture> mouseAt(WidgetTester tester, Offset at) async {
    final TestGesture g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: at);
    addTearDown(g.removePointer);
    await tester.pump();
    return g;
  }

  testWidgets('on when the mouse comes onto the view, off when it leaves', (WidgetTester tester) async {
    await tester.pumpWidget(app());
    final TestGesture g = await mouseAt(tester, const Offset(700, 500));
    expect(calls, isEmpty);
    await g.moveTo(const Offset(100, 400));
    await tester.pump();
    await g.moveTo(const Offset(120, 420));
    await tester.pump();
    expect(calls, <bool>[true]); // only changes are reported
    await g.moveTo(const Offset(700, 500));
    await tester.pump();
    expect(calls, <bool>[true, false]);
  });

  testWidgets('off over a popup that covers the view, on again beside it', (WidgetTester tester) async {
    popup = true;
    await tester.pumpWidget(app());
    final TestGesture g = await mouseAt(tester, const Offset(100, 400));
    expect(calls, <bool>[true]);
    await g.moveTo(const Offset(500, 100)); // view below, popup on top
    await tester.pump();
    expect(calls, <bool>[true, false]);
    await g.moveTo(const Offset(500, 400)); // below the popup, still on the view
    await tester.pump();
    expect(calls, <bool>[true, false, true]);
  });

  testWidgets('a popup opening under a still mouse turns the input off; closing turns it on',
      (WidgetTester tester) async {
    await tester.pumpWidget(app());
    await mouseAt(tester, const Offset(500, 100));
    expect(calls, <bool>[true]);
    setPopup(() => popup = true);
    await tester.pump();
    await tester.pump();
    expect(calls, <bool>[true, false]);
    setPopup(() => popup = false);
    await tester.pump();
    await tester.pump();
    expect(calls, <bool>[true, false, true]);
  });

  testWidgets('touch does not change it (touch input stays as it was)', (WidgetTester tester) async {
    await tester.pumpWidget(app());
    final TestGesture g = await tester.createGesture(kind: PointerDeviceKind.touch);
    await g.down(const Offset(100, 400));
    await tester.pump();
    await g.moveTo(const Offset(150, 420));
    await g.up();
    await tester.pump();
    expect(calls, isEmpty);
  });
}
