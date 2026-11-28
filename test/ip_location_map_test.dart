import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raah/core/ip_map_data.dart';
import 'package:raah/ui/ip_location_map.dart';

void main() {
  testWidgets(
    'retains the map through missing data and animates to a new scene',
    (tester) async {
      const first = IpMapScene(IpMapPoint(48.90, 13.18), [], 'DE', []);
      const second = IpMapScene(IpMapPoint(-27.48, 153.02), [], 'AU', []);
      final location = ValueNotifier<IpMapScene?>(first);
      addTearDown(location.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<IpMapScene?>(
              valueListenable: location,
              builder: (context, scene, _) => IpLocationMap(scene: scene),
            ),
          ),
        ),
      );
      final map = find.byKey(const ValueKey('ip-location-map'));
      final original = tester.element(map);
      expect(tester.getSize(map).height, 104);
      location.value = null;
      await tester.pump();
      expect(tester.element(map), same(original));
      expect(find.text('Previous IP location'), findsOneWidget);
      location.value = second;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(tester.element(map), same(original));
      expect(find.text('Previous IP location'), findsNothing);
      await tester.pumpAndSettle();
      expect(tester.element(map), same(original));
    },
  );
}
