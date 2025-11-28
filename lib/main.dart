import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workmanager/workmanager.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'dart:io' show Platform;
import 'dart:convert';
import 'dart:async';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  tz.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Asia/Kolkata')); // Set your timezone

  if (Platform.isAndroid) {
    Workmanager().initialize(callbackDispatcher, isInDebugMode: false);
  }

  runApp(const IPOGMPApp());
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    switch (task) {
      case 'daily_ipo_refresh':
        await fetchIPOData(forceRefresh: true);
        _setupDailyRefresh();
        break;
    }
    return true;
  });
}

void _setupDailyRefresh() {
  if (!Platform.isAndroid) return;

  final location = tz.local;
  var now = tz.TZDateTime.now(location);
  var scheduled = tz.TZDateTime(location, now.year, now.month, now.day, 8, 0);

  if (scheduled.isBefore(now)) {
    scheduled = scheduled.add(const Duration(days: 1));
  }

  final delay = scheduled.difference(now);

  Workmanager().registerOneOffTask(
    "daily_ipo_refresh_${DateTime.now().millisecondsSinceEpoch}",
    "daily_ipo_refresh",
    initialDelay: delay,
    constraints: Constraints(networkType: NetworkType.connected),
  );
}

class IPOGMPApp extends StatelessWidget {
  const IPOGMPApp({Key? key}) : super(key: key);
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'IPO GMP Tracker',
      theme: ThemeData(primarySwatch: Colors.blue, useMaterial3: true),
      darkTheme: ThemeData(
          primarySwatch: Colors.blue,
          useMaterial3: true,
          brightness: Brightness.dark),
      home: const IPOListScreen(),
    );
  }
}

class IPO {
  final String name;
  final String gmp;
  final String subscription;
  final String ipoSize;
  final double ipoSizeValue;
  final DateTime closeDate;
  final String status;

  IPO({
    required this.name,
    required this.gmp,
    required this.subscription,
    required this.ipoSize,
    required this.ipoSizeValue,
    required this.closeDate,
    required this.status,
  });
}

DateTime parseIPODate(String dateText) {
  if (dateText.isEmpty || dateText == '-' || dateText.toLowerCase() == 'null') {
    return DateTime.now().add(const Duration(days: 365));
  }

  try {
    final parts = dateText.split('-');
    if (parts.length == 2) {
      final day = int.tryParse(parts[0]) ?? 1;
      final monthStr = parts[1].toLowerCase();
      final months = {
        'jan': 1,
        'feb': 2,
        'mar': 3,
        'apr': 4,
        'may': 5,
        'jun': 6,
        'jul': 7,
        'aug': 8,
        'sep': 9,
        'oct': 10,
        'nov': 11,
        'dec': 12,
      };
      final month = months[monthStr];
      if (month == null) return DateTime.now().add(const Duration(days: 365));

      final now = DateTime.now();
      var testDate = DateTime(now.year, month, day);

      if (testDate.isAfter(now)) return testDate;

      final daysPast = now.difference(testDate).inDays;
      if (daysPast < 7) return testDate;
      if (daysPast > 180) return DateTime(now.year + 1, month, day);
      return testDate;
    }
  } catch (e) {
    print('Date parse error: $e');
  }
  return DateTime.now().add(const Duration(days: 365));
}

double parseIPOSize(String sizeText) {
  try {
    final cleaned = sizeText.replaceAll(RegExp(r'[₹,\s]'), '');
    if (cleaned.isEmpty || cleaned.toLowerCase() == 'n/a') return 0.0;
    final match = RegExp(r'[\d.]+').firstMatch(cleaned);
    return double.tryParse(match?.group(0) ?? '0') ?? 0.0;
  } catch (e) {
    return 0.0;
  }
}

class CacheHelper {
  static const String _key = 'ipo_data_cache';
  static const String _timestampKey = 'ipo_cache_timestamp';

  static Future<void> save(List<IPO> ipos) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = ipos
        .map((e) => {
              'name': e.name,
              'gmp': e.gmp,
              'subscription': e.subscription,
              'ipoSize': e.ipoSize,
              'ipoSizeValue': e.ipoSizeValue,
              'closeDate': e.closeDate.toIso8601String(),
              'status': e.status,
            })
        .toList();
    await prefs.setString(_key, json.encode(jsonList));
    await prefs.setInt(_timestampKey, DateTime.now().millisecondsSinceEpoch);
  }

  static Future<List<IPO>?> get() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = prefs.getString(_key);
    final timestamp = prefs.getInt(_timestampKey);

    if (jsonStr == null || timestamp == null) return null;

    final cacheDate = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final now = DateTime.now();
    final isSameDay = now.year == cacheDate.year &&
        now.month == cacheDate.month &&
        now.day == cacheDate.day;
    if (!isSameDay) return null;

    final List<dynamic> list = json.decode(jsonStr);
    return list
        .map((e) => IPO(
              name: e['name'],
              gmp: e['gmp'],
              subscription: e['subscription'],
              ipoSize: e['ipoSize'],
              ipoSizeValue: e['ipoSizeValue'],
              closeDate: DateTime.parse(e['closeDate']),
              status: e['status'],
            ))
        .toList();
  }
}

Future<List<IPO>> fetchIPOData({bool forceRefresh = false}) async {
  if (!forceRefresh) {
    final cached = await CacheHelper.get();
    if (cached != null && cached.isNotEmpty) {
      print('Using cached IPO data');
      return cached;
    }
  }

  try {
    const url = 'https://gmp-0v80.onrender.com/api/ipos';
    final response =
        await http.get(Uri.parse(url)).timeout(const Duration(seconds: 30));

    if (response.statusCode == 200) {
      final jsonData = json.decode(response.body);
      if (jsonData['success'] == true) {
        final List<dynamic> rawList = jsonData['data'];
        final List<IPO> ipos = [];

        for (var item in rawList) {
          try {
            final closeDate = parseIPODate(item['close'] ?? '');
            final sizeText = item['ipoSize'] ?? 'N/A';
            final daysUntil = closeDate.difference(DateTime.now()).inDays;
            final status = daysUntil < 0
                ? 'Closed'
                : (daysUntil <= 7 ? 'Open' : 'Upcoming');

            ipos.add(IPO(
              name: item['name'] ?? 'Unknown',
              gmp: item['gmp'] ?? '₹-- (0%)',
              subscription: item['subscription'] ?? 'N/A',
              ipoSize: sizeText,
              ipoSizeValue: parseIPOSize(sizeText),
              closeDate: closeDate,
              status: status,
            ));
          } catch (_) {}
        }

        ipos.sort((a, b) => a.closeDate.compareTo(b.closeDate));
        await CacheHelper.save(ipos);
        print('Fresh data cached: ${ipos.length} IPOs');
        return ipos;
      }
    }
  } catch (e) {
    print('Fetch error: $e');
  }

  return [
    IPO(
        name: 'Fallback IPO',
        gmp: '₹0',
        subscription: 'N/A',
        ipoSize: 'N/A',
        ipoSizeValue: 0,
        closeDate: DateTime.now().add(Duration(days: 5)),
        status: 'Open')
  ];
}

class IPOListScreen extends StatefulWidget {
  const IPOListScreen({Key? key}) : super(key: key);
  @override
  State<IPOListScreen> createState() => _IPOListScreenState();
}

class _IPOListScreenState extends State<IPOListScreen> {
  late Future<List<IPO>> _iposFuture;
  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  double _minSize = 0;
  String _statusFilter = 'All';
  bool _hideOld = true;
  bool _showFilters = false;
  Map<String, DateTime> _customReminders = {};

  @override
  void initState() {
    super.initState();
    _initNotifications();
    _requestPermissions();
    _loadReminders();
    _setupDailyRefresh();
    _iposFuture = fetchIPOData();
  }

  Future<void> _initNotifications() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    await _notifications.initialize(
      const InitializationSettings(android: android, iOS: ios),
    );

    // Create notification channel for Android
    if (Platform.isAndroid) {
      const AndroidNotificationChannel channel = AndroidNotificationChannel(
        'custom_ipo_reminders',
        'IPO Closing Alerts',
        description: 'Reminds you when an IPO is about to close',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        enableLights: true,
      );

      await _notifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(channel);
    }
  }

  Future<void> _requestPermissions() async {
    if (Platform.isAndroid) {
      final plugin = _notifications.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

      await plugin?.requestNotificationsPermission();

      // Request exact alarm permission for Android 12+
      await plugin?.requestExactAlarmsPermission();
    } else if (Platform.isIOS) {
      await _notifications
          .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          );
    }
  }

  Future<void> _loadReminders() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = prefs.getString('custom_reminders_v2');
    if (jsonStr != null) {
      final map = json.decode(jsonStr) as Map<String, dynamic>;
      final loaded =
          map.map((k, v) => MapEntry(k, DateTime.parse(v as String)));
      setState(() => _customReminders = loaded);

      final ipos = await _iposFuture;
      for (final entry in loaded.entries) {
        final ipo = ipos.firstWhere((i) => i.name == entry.key,
            orElse: () => IPO(
                name: entry.key,
                gmp: '',
                subscription: '',
                ipoSize: '',
                ipoSizeValue: 0,
                closeDate: entry.value,
                status: 'Unknown'));
        unawaited(_scheduleReminder(ipo, entry.value));
      }
    }
  }

  Future<void> _saveReminders() async {
    final prefs = await SharedPreferences.getInstance();
    final map =
        _customReminders.map((k, v) => MapEntry(k, v.toIso8601String()));
    await prefs.setString('custom_reminders_v2', json.encode(map));
  }

  Future<void> _refreshData() async {
    setState(() {
      _iposFuture = fetchIPOData(forceRefresh: true);
    });
  }

  int _daysUntil(DateTime d) => d.difference(DateTime.now()).inDays;
  Color _color(int days) => days < 0
      ? Colors.grey
      : days <= 1
          ? Colors.red
          : days <= 3
              ? Colors.orange
              : Colors.green;

  Future<void> _setCustomReminder(IPO ipo) async {
    final date = await showDatePicker(
      context: context,
      initialDate: ipo.closeDate.subtract(const Duration(days: 1)),
      firstDate: DateTime.now(),
      lastDate: ipo.closeDate,
    );
    if (date == null) return;

    final time =
        await showTimePicker(context: context, initialTime: TimeOfDay.now());
    if (time == null) return;

    final reminder =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (reminder.isAfter(ipo.closeDate)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Reminder must be before closing date')));
      return;
    }

    if (reminder.isBefore(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Reminder must be in the future')));
      return;
    }

    setState(() => _customReminders[ipo.name] = reminder);
    await _saveReminders();
    await _scheduleReminder(ipo, reminder);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(
              'Reminder set: ${DateFormat('dd MMM HH:mm').format(reminder)}')),
    );
  }

  Future<void> _scheduleReminder(IPO ipo, DateTime when) async {
    try {
      final tzWhen = tz.TZDateTime.from(when, tz.local);
      final now = tz.TZDateTime.now(tz.local);

      if (tzWhen.isBefore(now)) {
        print('Skipping past reminder for ${ipo.name}');
        return;
      }

      final notificationId = ipo.name.hashCode.abs();

      await _notifications.zonedSchedule(
        notificationId,
        'IPO Closing Soon! 🔔',
        '${ipo.name} closes on ${DateFormat('dd MMM yyyy').format(ipo.closeDate)}',
        tzWhen,
        NotificationDetails(
          android: AndroidNotificationDetails(
            'custom_ipo_reminders',
            'IPO Closing Alerts',
            channelDescription: 'Reminds you when an IPO is about to close',
            importance: Importance.max,
            priority: Priority.high,
            playSound: true,
            enableVibration: true,
            enableLights: true,
            color: Colors.red,
            ledColor: Colors.red,
            ledOnMs: 1000,
            ledOffMs: 500,
            ticker: 'IPO Closing Alert',
            styleInformation: BigTextStyleInformation(
              '${ipo.name} closes on ${DateFormat('dd MMM yyyy').format(ipo.closeDate)}',
              contentTitle: 'IPO Closing Soon! 🔔',
              summaryText: 'IPO Alert',
            ),
          ),
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentBadge: true,
            presentSound: true,
            sound: 'default',
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );

      print(
          'Scheduled notification for ${ipo.name} at $tzWhen (ID: $notificationId)');
    } catch (e) {
      print('Error scheduling notification: $e');
    }
  }

  void _cancelReminder(String name) async {
    setState(() => _customReminders.remove(name));
    await _saveReminders();
    final notificationId = name.hashCode.abs();
    await _notifications.cancel(notificationId);
    print('Cancelled notification ID: $notificationId');
  }

  List<IPO> _filter(List<IPO> all) => all.where((ipo) {
        if (ipo.ipoSizeValue < _minSize) return false;
        if (_statusFilter != 'All' && ipo.status != _statusFilter) return false;
        if (_hideOld && DateTime.now().difference(ipo.closeDate).inDays > 30)
          return false;
        return true;
      }).toList();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('IPO GMP Tracker'),
        actions: [
          IconButton(
            icon: Icon(
                _showFilters ? Icons.filter_alt : Icons.filter_alt_outlined),
            onPressed: () => setState(() => _showFilters = !_showFilters),
          ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _refreshData),
        ],
      ),
      body: Column(
        children: [
          if (_showFilters)
            Container(
              padding: const EdgeInsets.all(16),
              color: Theme.of(context).colorScheme.surfaceVariant,
              child: Column(children: [
                Text('Filters', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                Text('Min Size: ₹${_minSize.toInt()} Cr'),
                Slider(
                    value: _minSize,
                    min: 0,
                    max: 1000,
                    divisions: 20,
                    onChanged: (v) => setState(() => _minSize = v)),
                Wrap(
                    spacing: 8,
                    children: ['All', 'Open', 'Upcoming', 'Closed']
                        .map((s) => FilterChip(
                              label: Text(s),
                              selected: _statusFilter == s,
                              onSelected: (_) =>
                                  setState(() => _statusFilter = s),
                            ))
                        .toList()),
                SwitchListTile(
                    title: const Text('Hide old IPOs (>30 days)'),
                    value: _hideOld,
                    onChanged: (v) => setState(() => _hideOld = v)),
                Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                        onPressed: () => setState(() {
                              _minSize = 0;
                              _statusFilter = 'All';
                              _hideOld = true;
                            }),
                        child: const Text('Reset'))),
              ]),
            ),
          Expanded(
            child: FutureBuilder<List<IPO>>(
              future: _iposFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError ||
                    !snapshot.hasData ||
                    snapshot.data!.isEmpty) {
                  return Center(
                      child: Text('Error: ${snapshot.error ?? 'No data'}'));
                }

                final filtered = _filter(snapshot.data!);
                if (filtered.isEmpty) {
                  return const Center(child: Text('No IPOs match filters'));
                }

                return RefreshIndicator(
                  onRefresh: _refreshData,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(8),
                    itemCount: filtered.length,
                    itemBuilder: (context, i) {
                      final ipo = filtered[i];
                      final days = _daysUntil(ipo.closeDate);
                      final hasReminder =
                          _customReminders.containsKey(ipo.name);

                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(ipo.name,
                                            style: const TextStyle(
                                                fontSize: 18,
                                                fontWeight: FontWeight.bold)),
                                        if (hasReminder)
                                          Text(
                                              'Reminder: ${DateFormat('dd MMM HH:mm').format(_customReminders[ipo.name]!)}',
                                              style: TextStyle(
                                                  color: Colors.green[700],
                                                  fontSize: 12)),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 4),
                                          decoration: BoxDecoration(
                                            color:
                                                _color(days).withOpacity(0.2),
                                            border:
                                                Border.all(color: _color(days)),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text(ipo.status,
                                              style: TextStyle(
                                                  color: _color(days),
                                                  fontWeight: FontWeight.bold)),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Column(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 6),
                                        decoration: BoxDecoration(
                                            color: _color(days),
                                            borderRadius:
                                                BorderRadius.circular(12)),
                                        child: Text(
                                            days < 0 ? 'Closed' : '$days days',
                                            style: const TextStyle(
                                                color: Colors.white)),
                                      ),
                                      IconButton(
                                        icon: Icon(
                                            hasReminder
                                                ? Icons.alarm_on
                                                : Icons.alarm_add,
                                            color: hasReminder
                                                ? Colors.green
                                                : Colors.grey),
                                        onPressed: () => hasReminder
                                            ? _cancelReminder(ipo.name)
                                            : _setCustomReminder(ipo),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(children: [
                                Expanded(
                                    child: _Info(
                                        'GMP', ipo.gmp, Icons.trending_up)),
                                Expanded(
                                    child: _Info('Subscription',
                                        ipo.subscription, Icons.people))
                              ]),
                              const SizedBox(height: 8),
                              Row(children: [
                                Expanded(
                                    child: _Info('Size', ipo.ipoSize,
                                        Icons.account_balance_wallet)),
                                Expanded(
                                    child: _Info(
                                        'Closes',
                                        DateFormat('dd MMM yyyy')
                                            .format(ipo.closeDate),
                                        Icons.calendar_today))
                              ]),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Info extends StatelessWidget {
  final String label, value;
  final IconData icon;
  const _Info(this.label, this.value, this.icon);
  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Icon(icon, size: 16, color: Colors.grey[600]),
      const SizedBox(width: 8),
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 12, color: Colors.grey[600])),
        Text(value,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      ])),
    ]);
  }
}
