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

  testWidgets('New installation sees the introduction before registration', (tester) async {
    var registrations = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'notificationStatus') return true;
          if (call.method == 'onboardingSeen') return false;
          if (call.method == 'register') {
            registrations++;
            return '7K3M-9R4T';
          }
          if (call.method == 'listTopics' || call.method == 'listKeys') return '[]';
          return null;
        });

    await tester.pumpWidget(const MaterialApp(home: AlarmTest()));
    await tester.pumpAndSettle();
    expect(find.text('Get started'), findsOneWidget);
    expect(registrations, 0);
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(registrations, 1);
    expect(find.text('7K3M-9R4T'), findsOneWidget);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('Creating a topic shows progress and its credentials', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'notificationStatus' || call.method == 'onboardingSeen') return true;
          if (call.method == 'register') return '7K3M-9R4T';
          if (call.method == 'listTopics' || call.method == 'listKeys') return '[]';
          if (call.method == 'createTopic') return '{"id":"topic1","send_key":"secret"}';
          return null;
        });
    await tester.pumpWidget(const MaterialApp(home: AlarmTest()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Topics'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create topic'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Night shift');
    await tester.tap(find.text('Create'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Creating topic'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.text('Topic created'), findsOneWidget);
    expect(find.text('secret'), findsOneWidget);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}
