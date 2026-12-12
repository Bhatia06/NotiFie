import 'package:alert_phone/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('alert/test');

  testWidgets('Registration shows the assigned phone ID', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'notificationStatus') return true;
          if (call.method == 'register') return '7K3M-9R4T';
          if (call.method == 'listTopics' || call.method == 'listKeys') return '[]';
          return null;
        });
    await tester.pumpWidget(const MaterialApp(home: AlarmTest()));
    await tester.pumpAndSettle();
    expect(find.text('7K3M-9R4T'), findsOneWidget);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}
