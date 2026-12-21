import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() => runApp(MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: ThemeData(
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff81b6ff), brightness: Brightness.dark, surface: const Color(0xff111c32)),
    scaffoldBackgroundColor: const Color(0xff070d1b),
    fontFamily: 'sans-serif',
    useMaterial3: true,
    appBarTheme: const AppBarTheme(backgroundColor: Color(0xff070d1b), foregroundColor: Colors.white),
    cardTheme: CardThemeData(color: const Color(0xff111d32), elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: Color(0xff263852)))),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: const Color(0xff101b2e),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0xff30425d))),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: const BorderSide(color: Color(0xff30425d)))),
    elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(
      backgroundColor: const Color(0xff1d3555), foregroundColor: const Color(0xffe4efff),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16), elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)))),
  ),
  home: const AlarmTest(),
));

class AlarmTest extends StatefulWidget {
  const AlarmTest({super.key});
  @override
  State<AlarmTest> createState() => _AlarmTestState();
}

class _AlarmTestState extends State<AlarmTest> with WidgetsBindingObserver {
  static const channel = MethodChannel('alert/test');
  bool? notificationsEnabled;
  bool requestedPermission = false;
  bool? onboardingSeen;
  int page = 0;
  Map<String, dynamic> profile = {};
  String? phoneId;
  String? sendKey;
  List<dynamic> topics = [];
  List<dynamic> senderKeys = [];
  String? pendingInvite;
  bool handlingInvite = false;
  final topicName = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    channel.setMethodCallHandler((call) async {
      if (call.method == 'inviteReceived') {
        pendingInvite = call.arguments as String?;
        if (notificationsEnabled == true) await acceptInvite();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        channel.invokeMethod<String>('inviteLink').then((link) {
          if (link != null) {
            pendingInvite = link;
            if (notificationsEnabled == true && phoneId != null) acceptInvite();
          }
        });
        checkNotifications();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) checkNotifications();
  }

  Future<void> checkNotifications() async {
    try {
      var enabled = await channel.invokeMethod<bool>('notificationStatus') ?? false;
      if (!enabled && !requestedPermission) {
        requestedPermission = true;
        enabled = await channel.invokeMethod<bool>('requestNotificationPermission') ?? false;
      }
      final seen = onboardingSeen ?? await channel.invokeMethod<bool>('onboardingSeen') ?? true;
      if (!mounted) return;
      setState(() { notificationsEnabled = enabled; onboardingSeen = seen; });
      if (enabled && seen && phoneId == null) call('register');
      if (enabled && pendingInvite != null) acceptInvite();
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not check notifications.')));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    channel.setMethodCallHandler(null);
    topicName.dispose();
    super.dispose();
  }

  Future<void> topicCall(String method, {String? topic, String? value}) async {
    try {
      final response = await channel.invokeMethod<String>(method, {'topic': topic, 'value': value});
      final result = jsonDecode(response!);
      if (!mounted) return;
      if (method == 'listTopics') {
        setState(() => topics = result as List<dynamic>);
      } else if (method == 'listKeys') {
        setState(() => senderKeys = result as List<dynamic>);
      } else if (method == 'createInvite') {
        final link = 'notifie://invite/${result['token']}';
        await showDialog<void>(context: context, builder: (context) => AlertDialog(
          title: const Text('Invite to topic'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Single use. Expires in 24 hours.'),
            const SizedBox(height: 16),
            Container(color: Colors.white, padding: const EdgeInsets.all(12),
              child: QrImageView(data: link, size: 200)),
            copyBox('Invite link', link),
          ])),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
        ));
      } else if (method == 'createTopic') {
        await details('Topic created', {'Topic ID': result['id'], 'Send key': result['send_key']});
        await topicCall('listTopics');
      } else if (method == 'rotateTopic') {
        await details('New send key', {'Send key': result['key']});
      } else if (method == 'redeemInvite') {
        await details('Topic joined', {'Topic': result['name'], 'Topic ID': result['id']});
        await topicCall('listTopics');
      } else if (method == 'memberDetails') {
        final isOwner = topics.any((item) => item['id'] == topic && item['owner'] == true);
        await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
          title: const Text('Members'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
            children: (result as List).map((member) => ListTile(
              title: Text(member['name'] ?? 'Unnamed user'),
              subtitle: Text(member['id']),
              trailing: (member['id'] as String).replaceAll('-', '') == phoneId?.replaceAll('-', '')
                ? Text(isOwner ? 'Owner' : 'You')
                : !isOwner ? null : IconButton(icon: const Icon(Icons.person_remove_outlined), tooltip: 'Remove member',
                    onPressed: () async {
                      Navigator.pop(dialogContext);
                      final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                        title: const Text('Remove member?'),
                        content: const Text('This member will stop receiving future topic alerts. Unused invitations will be invalidated.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove'))],
                      ));
                      if (confirmed == true) await topicCall('removeMember', topic: topic, value: member['id']);
                    }),
            )).toList())),
          actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Done'))],
        ));
      } else {
        if (method == 'deleteTopic') await topicCall('listTopics');
        if (method == 'revokeKey') {
          setState(() => sendKey = null);
          await topicCall('listKeys');
        }
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Done')));
      }
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Topic request failed.')));
    }
  }

  Future<void> call(String method) async {
    try {
      final value = await channel.invokeMethod<String>(method);
      if (!mounted) return;
      setState(() {
        if (method == 'register') phoneId = value;
        if (method == 'createKey') sendKey = value;
      });
      if (method == 'register') {
        await topicCall('listTopics');
        await topicCall('listKeys');
        await loadProfile();
        if (pendingInvite != null) await acceptInvite();
      }
      if (method == 'createKey' && value != null) {
        await details('Send key', {'Send key': value});
        await topicCall('listKeys');
      }
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Request failed.')));
    }
  }

  Widget copyBox(String label, String value) => ListTile(
    title: Text(label), subtitle: SelectableText(value),
    trailing: IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy), onPressed: () {
      Clipboard.setData(ClipboardData(text: value));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$label copied')));
    }),
  );

  Future<void> details(String title, Map<String, dynamic> values) async {
    await showDialog<void>(context: context, builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
        children: values.entries.map((item) => copyBox(item.key, item.value.toString())).toList())),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    ));
  }

  Future<void> loadProfile() async {
    try {
      final response = await channel.invokeMethod<String>('getProfile');
      if (response != null && mounted) setState(() => profile = jsonDecode(response) as Map<String, dynamic>);
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not load profile.')));
    }
  }

  Future<void> editProfile() async {
    final name = TextEditingController(text: profile['name'] as String? ?? '');
    final phone = TextEditingController(text: profile['phone'] as String? ?? '');
    final email = TextEditingController(text: profile['email'] as String? ?? '');
    final values = await showDialog<Map<String, String>>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Your profile'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: name, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Name')),
        const SizedBox(height: 16),
        TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Mobile number')),
        const SizedBox(height: 16),
        TextField(controller: email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, {'name': name.text.trim(), 'phone': phone.text.trim(), 'email': email.text.trim()}), child: const Text('Save')),
      ],
    ));
    name.dispose(); phone.dispose(); email.dispose();
    if (values == null || !mounted) return;
    try {
      final response = await channel.invokeMethod<String>('saveProfile', {'value': jsonEncode(values)});
      if (response != null && mounted) setState(() => profile = jsonDecode(response) as Map<String, dynamic>);
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not save profile.')));
    }
  }

  Future<void> acceptInvite() async {
    final link = pendingInvite;
    if (link == null || phoneId == null || !mounted || handlingInvite) return;
    handlingInvite = true;
    pendingInvite = null;
    try {
    final uri = Uri.tryParse(link);
    if (uri == null || uri.scheme != 'notifie' || uri.host != 'invite' || uri.pathSegments.length != 1) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invalid invitation')));
      return;
    }
    final preview = await channel.invokeMethod<String>('previewInvite', {'value': uri.pathSegments.single});
    final name = (jsonDecode(preview!) as Map<String, dynamic>)['name'] as String;
    if (!mounted) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Join topic?'),
      content: Text('Join "$name" to receive its alerts?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Join')),
      ],
    ));
    if (confirmed == true) await topicCall('redeemInvite', value: uri.pathSegments.single);
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not check invitation.')));
    } finally {
      handlingInvite = false;
    }
  }

  Future<void> chooseTopicSound(dynamic topic) async {
    var selected = (topic['sound'] as String?) ?? '';
    if (!['', 'chime', 'pulse'].contains(selected)) selected = '';
    final sound = await showDialog<String>(context: context, builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) => AlertDialog(
        title: const Text('Topic sound'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Choose the sound for alerts sent to everyone in this topic. The default uses each person’s selected alert sound.'),
          const SizedBox(height: 12),
          for (final option in [('', 'Personal default'), ('chime', 'Chime'), ('pulse', 'Pulse')])
            Row(children: [
              Expanded(child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(selected == option.$1 ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(option.$2), selected: selected == option.$1,
                onTap: () => setDialogState(() => selected = option.$1),
              )),
              IconButton(tooltip: 'Preview ${option.$2}', icon: const Icon(Icons.play_circle_outline), onPressed: () async {
                try {
                  await channel.invokeMethod('previewTopicSound', {'soundId': option.$1.isEmpty ? 'default' : option.$1});
                } on PlatformException catch (error) {
                  if (dialogContext.mounted) ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not preview sound.')));
                }
              }),
            ]),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, selected), child: const Text('Save')),
        ],
      ),
    ));
    if (sound == null || !mounted) return;
    try {
      await channel.invokeMethod<String>('setTopicSound', {'topic': topic['id'], 'value': sound});
      if (!mounted) return;
      await topicCall('listTopics');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Topic sound updated.')));
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not update topic sound.')));
    }
  }

  void openTopic(dynamic topic) {
    showModalBottomSheet<void>(context: context, showDragHandle: true, builder: (sheetContext) => SafeArea(
            child: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(20), child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Text(topic['name'], style: Theme.of(context).textTheme.headlineSmall),
                copyBox('Topic ID', topic['id']),
                TextButton(onPressed: () { Navigator.pop(sheetContext); topicCall('memberDetails', topic: topic['id']); }, child: const Text('Show members')),
                if (topic['owner'] == true) ...[
                  FilledButton.icon(onPressed: () { Navigator.pop(sheetContext); topicCall('createInvite', topic: topic['id']); }, icon: const Icon(Icons.qr_code), label: const Text('Invite member')),
                  TextButton.icon(onPressed: () { Navigator.pop(sheetContext); chooseTopicSound(topic); }, icon: const Icon(Icons.music_note_outlined), label: const Text('Topic sound')),
                  TextButton(onPressed: () async {
                    Navigator.pop(sheetContext);
                    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                      title: const Text('Rotate send key?'),
                      content: const Text('Existing integrations using the old key will stop working.'),
                      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Rotate'))],
                    ));
                    if (confirmed == true) await topicCall('rotateTopic', topic: topic['id'], value: 'send');
                  }, child: const Text('Rotate topic send key')),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: const Color(0xffffa8aa)),
                    onPressed: () async {
                      Navigator.pop(sheetContext);
                      final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                        title: const Text('Delete this topic?'),
                        content: Text('“${topic['name']}” and its members and invitations will be permanently deleted. This cannot be undone.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                          FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: const Color(0xffa93642), foregroundColor: Colors.white),
                            onPressed: () => Navigator.pop(context, true), child: const Text('Delete topic')),
                        ],
                      ));
                      if (confirmed == true) await topicCall('deleteTopic', topic: topic['id']);
                    },
                    icon: const Icon(Icons.delete_outline), label: const Text('Delete topic')),
                ],
              ],
            ))),
          ));
  }

  Future<void> scanInvite() async {
    var detected = false;
    final link = await Navigator.push<String>(context, MaterialPageRoute(builder: (context) => Scaffold(
      appBar: AppBar(title: const Text('Scan invitation')),
      body: MobileScanner(onDetect: (capture) {
        final value = capture.barcodes.firstOrNull?.rawValue;
        if (!detected && value != null) {
          detected = true;
          Navigator.pop(context, value);
        }
      }),
    )));
    if (link != null) {
      pendingInvite = link;
      await acceptInvite();
    }
  }

  Future<void> createTopic() async {
    topicName.clear();
    final name = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Cancel',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 240),
      transitionBuilder: (context, animation, secondary, child) => FadeTransition(
        opacity: animation,
        child: ScaleTransition(scale: Tween(begin: 0.96, end: 1.0).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)), child: child),
      ),
      pageBuilder: (dialogContext, animation, secondary) => AlertDialog(
        title: const Text('Create a topic'),
        content: TextField(
          controller: topicName,
          autofocus: true,
          maxLength: 100,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Enter your topic name'),
          onSubmitted: (value) {
            if (value.trim().isNotEmpty) Navigator.pop(dialogContext, value.trim());
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            final name = topicName.text.trim();
            if (name.isNotEmpty) Navigator.pop(dialogContext, name);
          }, child: const Text('Create')),
        ],
      ),
    );
    if (name == null || !mounted) return;

    final state = ValueNotifier<int>(0);
    final timer = Stopwatch()..start();
    final progress = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(canPop: false, child: AlertDialog(
        content: ValueListenableBuilder<int>(valueListenable: state, builder: (context, value, child) =>
          Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedSwitcher(duration: const Duration(milliseconds: 300), child: value == 0
              ? const SizedBox(key: ValueKey('loading'), width: 48, height: 48, child: CircularProgressIndicator())
              : Icon(value == 1 ? Icons.check_circle_rounded : Icons.cancel_rounded,
                  key: ValueKey(value), size: 56, color: value == 1 ? Colors.greenAccent : Colors.redAccent)),
            const SizedBox(height: 20),
            Text(value == 0 ? 'Creating topic' : value == 1 ? 'Topic created' : 'Could not create topic',
              style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
            if (value == 0) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Adding to server…')),
          ]),
        ),
      )),
    );
    Map<String, dynamic>? created;
    String? failure;
    try {
      final response = await channel.invokeMethod<String>('createTopic', {'value': name});
      created = jsonDecode(response!) as Map<String, dynamic>;
    } on PlatformException catch (error) {
      failure = error.message ?? 'Please try again.';
    } catch (_) {
      failure = 'Please check your connection and try again.';
    }
    final remaining = const Duration(seconds: 2) - timer.elapsed;
    if (!remaining.isNegative) await Future<void>.delayed(remaining);
    if (!mounted) { state.dispose(); return; }
    state.value = created == null ? 2 : 1;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) { state.dispose(); return; }
    Navigator.of(context, rootNavigator: true).pop();
    await progress;
    state.dispose();
    if (!mounted) return;
    if (created != null) {
      await details('Topic created', {'Topic ID': created['id'], 'Send key': created['send_key']});
      await topicCall('listTopics');
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(failure ?? 'Please try again.')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Row(children: [
      ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.asset('assets/logo.png', width: 34, height: 34)),
      const SizedBox(width: 10),
      const Text('notifie', style: TextStyle(fontWeight: FontWeight.w700, letterSpacing: -.5)),
      const Text('.', style: TextStyle(color: Color(0xff85baff), fontWeight: FontWeight.bold)),
    ])),
    drawer: notificationsEnabled == true && onboardingSeen == true ? Drawer(
      backgroundColor: const Color(0xff101927),
      child: SafeArea(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 20, 12, 16), child: Row(children: [
          ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.asset('assets/logo.png', width: 36, height: 36)),
          const SizedBox(width: 12),
          const Expanded(child: Text('NotiFie', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
          Builder(builder: (context) => IconButton(tooltip: 'Close menu', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close))),
        ])),
        ListTile(leading: const Icon(Icons.phone_android_outlined), title: const Text('Device'), selected: page == 0,
          onTap: () { Navigator.pop(context); setState(() => page = 0); }),
        ListTile(leading: const Icon(Icons.settings_outlined), title: const Text('Settings'), selected: page == 2,
          onTap: () { Navigator.pop(context); setState(() => page = 2); }),
        ListTile(leading: const Icon(Icons.help_outline), title: const Text('How to use NotiFie'), selected: page == 3,
          onTap: () { Navigator.pop(context); setState(() => page = 3); }),
        const Divider(height: 32),
        ListTile(leading: const Icon(Icons.groups_outlined), title: const Text('Your topics'),
          trailing: const Icon(Icons.chevron_right), selected: page == 1,
          onTap: () { Navigator.pop(context); setState(() => page = 1); }),
        Expanded(child: topics.isEmpty
          ? const Padding(padding: EdgeInsets.fromLTRB(24, 4, 24, 0), child: Text('No topics yet', style: TextStyle(color: Color(0xffa6b8d2))))
          : ListView.builder(padding: const EdgeInsets.only(bottom: 16), itemCount: topics.length, itemBuilder: (context, index) {
              final topic = topics[index];
              return ListTile(dense: true, contentPadding: const EdgeInsets.only(left: 56, right: 16),
                title: Text(topic['name'], maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(topic['owner'] == true ? 'Owner · ${topic['id']}' : 'Member · ${topic['id']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () { Navigator.pop(context); setState(() => page = 1); openTopic(topic); });
            })),
      ])),
    ) : null,
    body: notificationsEnabled != true
      ? Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Enable notifications to use Alert phone.'),
            if (notificationsEnabled == false) ...[
              const SizedBox(height: 16),
              ElevatedButton(onPressed: () => channel.invokeMethod('notificationSettings'), child: const Text('Open notification settings')),
            ],
          ]),
        ))
      : onboardingSeen == false ? SafeArea(child: Center(child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TweenAnimationBuilder<double>(tween: Tween(begin: 0, end: 1), duration: const Duration(milliseconds: 600),
              builder: (context, value, child) => Opacity(opacity: value, child: child),
              child: ClipRRect(borderRadius: BorderRadius.circular(30), child: Image.asset('assets/logo.png', width: 104, height: 104))),
            const SizedBox(height: 36),
            const Text('WELCOME TO NOTIFIE', style: TextStyle(color: Color(0xff8cbaff), fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.8)),
            const SizedBox(height: 16),
            Text('Get started\nwith NotiFie.', style: Theme.of(context).textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w700, height: 1.12)),
            const SizedBox(height: 16),
            const Text('Register this phone to receive alerts. You can join a topic or connect your own tools after setup.', style: TextStyle(color: Color(0xffacbfdc), height: 1.6, fontSize: 16)),
            const SizedBox(height: 32),
            SizedBox(width: double.infinity, child: FilledButton(
              onPressed: () async {
                await channel.invokeMethod('completeOnboarding');
                if (!mounted) return;
                setState(() => onboardingSeen = true);
                await call('register');
              },
              child: const Padding(padding: EdgeInsets.all(12), child: Text('Get started')),
            )),
          ]),
        ))) : SingleChildScrollView(child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (page == 0) ...[
        const SizedBox(height: 12),
        Text('Your device', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        const Text('Manage this phone and its sender access.', style: TextStyle(color: Color(0xffa6b8d2), height: 1.5)),
        const SizedBox(height: 24),
        ElevatedButton(onPressed: () => call('register'), child: const Text('Register phone')),
        if (phoneId != null) copyBox('Your phone ID', phoneId!),
        const Divider(height: 40),
        Text('Developer', style: Theme.of(context).textTheme.titleLarge),
        const Text('Create and manage keys for sending alerts to this phone.'),
        if (phoneId != null) ElevatedButton(onPressed: () => call('createKey'), child: const Text('Create send key')),
        if (sendKey != null) copyBox('New send key', sendKey!),
        for (final key in senderKeys) Card(child: ListTile(
          title: Text(key['label'] ?? 'Sender'),
          subtitle: Text('Key ID: ${key['id']}'),
          trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Revoke key',
            onPressed: () async {
              final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
                title: const Text('Revoke this key?'),
                content: const Text('The sender will no longer be able to send alerts using this key.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Revoke')),
                ],
              ));
              if (confirmed == true) await topicCall('revokeKey', value: key['id']);
            }),
        )),
        ],
        if (page == 1) ...[
        const SizedBox(height: 24),
        Text('Your topics', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        const Text('Create a topic or join one with an invitation.', style: TextStyle(color: Color(0xffa6b8d2))),
        const SizedBox(height: 16),
        SizedBox(width: double.infinity, child: FilledButton.icon(
          onPressed: createTopic, icon: const Icon(Icons.add_rounded), label: const Text('Create topic'))),
        const Divider(height: 40),
        SizedBox(width: double.infinity, child: ElevatedButton.icon(onPressed: scanInvite,
          icon: const Icon(Icons.qr_code_scanner), label: const Text('Scan QR to join'))),
        const SizedBox(height: 12),
        SizedBox(width: double.infinity, child: ElevatedButton.icon(icon: const Icon(Icons.link_rounded), onPressed: () async {
          final controller = TextEditingController();
          final link = await showDialog<String>(context: context, builder: (context) => AlertDialog(
            title: const Text('Join with invite link'),
            content: TextField(controller: controller, decoration: const InputDecoration(labelText: 'Invitation link')),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Continue'))],
          ));
          controller.dispose();
          if (link != null) { pendingInvite = link; await acceptInvite(); }
        }, label: const Text('Enter invite link'))),
        const SizedBox(height: 32),
        Text('All topics', style: Theme.of(context).textTheme.titleLarge),
        if (topics.isEmpty) const Text('No topics yet.'),
        for (final topic in topics) Padding(padding: const EdgeInsets.only(top: 12), child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1), duration: const Duration(milliseconds: 350),
          builder: (context, value, child) => Opacity(opacity: value, child: child),
          child: Card(child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          leading: CircleAvatar(backgroundColor: const Color(0xff1d3555), child: Text(
            (topic['name'] as String).trim().isEmpty ? '?' : (topic['name'] as String).trim().substring(0, 1).toUpperCase(),
            style: const TextStyle(color: Color(0xffb9d7ff)))),
          title: Text(topic['name']),
          subtitle: topic['owner'] == true ? const Text('YOU ARE THE OWNER', style: TextStyle(color: Colors.greenAccent)) : const Text('Member'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => openTopic(topic),
        )))),
        const Divider(height: 40),
        ],
        if (page == 3) ...[
        Text('How to use NotiFie', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 24),
        const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.phone_android), title: Text('Register your phone'), subtitle: Text('Your phone ID appears on the Device screen.')),
        const Divider(),
        const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.group_outlined), title: Text('Create or join a topic'), subtitle: Text('Create a topic, then open it and choose Invite member. To join someone else, scan their QR code or enter their invite link.')),
        const Divider(),
        const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.key_outlined), title: Text('Connect a sender'), subtitle: Text('Create a send key on your device or topic. Give it securely to the developer, who sends alerts using the topic or phone ID.')),
        const Divider(),
        const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.notifications_active_outlined), title: Text('Check your alerts'), subtitle: Text('Choose your sound and run a test in Settings. Press Stop when an alert arrives.')),
        ],
        if (page == 2) ...[
        Text('Settings', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        const Text('Make NotiFie feel right for you.', style: TextStyle(color: Color(0xffa6b8d2))),
        const SizedBox(height: 24),
        Card(child: ListTile(leading: const Icon(Icons.person_outline), title: const Text('Your profile'),
          subtitle: Text((profile['name'] as String?)?.isNotEmpty == true ? profile['name'] : 'Unnamed user'),
          trailing: const Icon(Icons.chevron_right),
          onTap: phoneId == null ? null : editProfile)),
        Card(child: ListTile(leading: const Icon(Icons.music_note_outlined), title: const Text('Alert sound'),
          subtitle: const Text('Choose the sound for your alerts'), trailing: const Icon(Icons.chevron_right),
          onTap: () => channel.invokeMethod('sound'))),
        Card(child: ListTile(leading: const Icon(Icons.notifications_outlined), title: const Text('Notifications'),
          subtitle: const Text('Manage notification permissions'), trailing: const Icon(Icons.open_in_new),
          onTap: () => channel.invokeMethod('notificationSettings'))),
        const SizedBox(height: 24),
        Text('Test your alarm', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        const Text('Schedule a test and lock your phone.'),
        ElevatedButton(onPressed: () async {
          try {
            await channel.invokeMethod('schedule');
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Test scheduled. Lock your phone now.')));
          } on PlatformException catch (error) {
            if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? 'Could not schedule the test.')));
          }
        }, child: const Text('Test alarm in 30 seconds')),
        ],
      ]),
    )),
  );
}
