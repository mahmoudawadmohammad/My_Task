import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:workmanager/workmanager.dart'; // 👈 أضفنا هاد

// معالج إشعارات الخلفية
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  print('📬 Background message: ${message.messageId}');
}

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _localNotifications =
  FlutterLocalNotificationsPlugin();

  static const String _channelId = 'task_reminders_channel';
  static const String _channelName = 'Task Reminders';
  static const String _channelDesc =
      'Notifications for task reminders and deadlines';

  // 👇 لحفظ الـ Timers عشان نقدر نلغيها
  final Map<int, Timer> _scheduledHistoryTimers = {};

  bool _initialized = false;

  // ============ التهيئة ============
  Future<void> initialize() async {
    if (_initialized) return;

    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
    await _requestPermissions();
    tz.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Damascus'));
    await _initializeLocalNotifications();
    _setupForegroundListener();

    _initialized = true;
    print('✅ NotificationService initialized');

    await debugPendingNotifications();
  }

  Future<void> _requestPermissions() async {
    final settings =
    await _fcm.requestPermission(alert: true, badge: true, sound: true);
    print('🔔 FCM Permission: ${settings.authorizationStatus}');

    if (Platform.isAndroid) {
      final androidPlugin = _localNotifications
          .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

      await androidPlugin?.requestNotificationsPermission();
      await androidPlugin?.requestExactAlarmsPermission();

      try {
        final canSchedule = await androidPlugin?.canScheduleExactNotifications();
        print('🔔 Can schedule exact alarms: $canSchedule');
      } catch (e) {
        print('❌ Error checking exact alarm permission: $e');
      }
    }
  }

  Future<void> _initializeLocalNotifications() async {
    const androidSettings =
    AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidSettings);

    await _localNotifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (response) async {
        print('👆 Notification tapped: ${response.payload}');
      },
    );

    if (Platform.isAndroid) {
      await _localNotifications
          .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(
        const AndroidNotificationChannel(
          _channelId,
          _channelName,
          description: _channelDesc,
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
        ),
      );
    }
  }

  void _setupForegroundListener() {
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      if (message.notification != null) {
        _showLocalNotification(
          title: message.notification!.title ?? '',
          body: message.notification!.body ?? '',
        );
      }
    });
  }

  // ============ حفظ الإشعار في السجل ============
  Future<void> _saveNotificationToHistory({
    required String title,
    required String body,
    DateTime? timestamp,
    String? taskId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final List<String> history =
          prefs.getStringList('notification_history') ?? [];

      final ts = (timestamp ?? DateTime.now()).toIso8601String();

      final isDuplicate = history.any((e) {
        try {
          final map = jsonDecode(e) as Map<String, dynamic>;
          return map['taskId'] == taskId &&
              map['title'] == title &&
              map['timestamp'] == ts;
        } catch (_) {
          return false;
        }
      });

      if (isDuplicate) {
        print('⏭️ Skipped duplicate notification: $title');
        return;
      }

      final notification = {
        'title': title,
        'body': body,
        'timestamp': ts,
        'taskId': taskId,
      };

      history.insert(0, jsonEncode(notification));

      if (history.length > 50) {
        history.removeRange(50, history.length);
      }

      await prefs.setStringList('notification_history', history);
      print('📝 Notification saved to history: $title');
    } catch (e) {
      print('❌ Error saving notification: $e');
    }
  }

  // ============ عرض إشعار فوري ============
  Future<void> _showLocalNotification({
    required String title,
    required String body,
    String? taskId,
  }) async {
    await _saveNotificationToHistory(
      title: title,
      body: body,
      taskId: taskId,
    );

    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: _channelDesc,
        importance: Importance.max,
        priority: Priority.high,
      ),
    );
    await _localNotifications.show(
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
      title,
      body,
      details,
    );
  }

  // ============ جدولة إشعارات المهمة الثلاثة (الطريقة القديمة - دقيقة) ============
  Future<void> scheduleTaskNotifications({
    required String taskId,
    required String taskTitle,
    required DateTime taskDate,
    required String startTimeStr,
    required String endTimeStr,
    required bool isArabic,
  }) async {
    final startTime = _parseTimeString(startTimeStr, taskDate);
    final endTime = _parseTimeString(endTimeStr, taskDate);
    final reminderTime = startTime.subtract(const Duration(minutes: 10));

    final baseId = taskId.hashCode;
    final reminderId = baseId + 1;
    final startId = baseId + 2;
    final endId = baseId + 3;

    final now = DateTime.now();

    print('🕐 Scheduling for task: $taskTitle');
    print('   - Now: $now');
    print('   - Start: $startTime');
    print('   - End: $endTime');
    print('   - Reminder: $reminderTime');

    if (reminderTime.isAfter(now)) {
      await _scheduleNotification(
        id: reminderId,
        title: isArabic ? '🔔 تذكير بمهمة' : '🔔 Task Reminder',
        body: isArabic
            ? 'مهمة "$taskTitle" ستبدأ بعد 10 دقائق.'
            : 'Task "$taskTitle" starts in 10 minutes.',
        scheduledDate: reminderTime,
        payload: 'task_$taskId',
        taskId: taskId,
      );
    } else {
      print('⏭️ Skipping reminder (time passed)');
    }

    if (startTime.isAfter(now)) {
      await _scheduleNotification(
        id: startId,
        title: isArabic ? '▶️ حان وقت المهمة' : '▶️ Task Started',
        body: isArabic
            ? 'مهمة "$taskTitle" قد بدأت الآن.'
            : 'Task "$taskTitle" has started now.',
        scheduledDate: startTime,
        payload: 'task_$taskId',
        taskId: taskId,
      );
    } else {
      print('⏭️ Skipping start (time passed)');
    }

    if (endTime.isAfter(now)) {
      await _scheduleNotification(
        id: endId,
        title: isArabic ? '⏹️ انتهى وقت المهمة' : '⏹️ Task Time Ended',
        body: isArabic
            ? 'انتهى وقت مهمة "$taskTitle". يرجى إكمالها أو تمديدها.'
            : 'Task "$taskTitle" time is up. Please complete or extend it.',
        scheduledDate: endTime,
        payload: 'task_$taskId',
        taskId: taskId,
      );
    } else {
      print('⏭️ Skipping end (time passed)');
    }

    print('✅ Scheduled 3 notifications for task: $taskTitle');

    await debugPendingNotifications();
  }

  // ============ جدولة WorkManager (حل احتياطي - دقيق) ============
  Future<void> scheduleWorkManagerForTask({
    required String taskId,
    required String taskTitle,
    required DateTime taskDate,
    required String startTimeStr,
    required String endTimeStr,
    required bool isArabic,
  }) async {
    final startTime = _parseTimeString(startTimeStr, taskDate);
    final endTime = _parseTimeString(endTimeStr, taskDate);
    final reminderTime = startTime.subtract(const Duration(minutes: 10));

    final now = DateTime.now();

    // 1. تذكير (قبل 10 دقائق)
    if (reminderTime.isAfter(now)) {
      try {
        await Workmanager().registerOneOffTask(
          "task_${taskId}_reminder",
          "task_reminder",
          initialDelay: reminderTime.difference(now),
          inputData: {
            'taskId': taskId,
            'taskTitle': taskTitle,
            'type': 'reminder',
            'isArabic': isArabic,
          },
          constraints: Constraints(networkType: NetworkType.notRequired),
          existingWorkPolicy: ExistingWorkPolicy.replace,
        );
        print('✅ WorkManager reminder scheduled for: $taskTitle');
      } catch (e) {
        print('❌ Error scheduling WorkManager reminder: $e');
      }
    }

    // 2. بدء
    if (startTime.isAfter(now)) {
      try {
        await Workmanager().registerOneOffTask(
          "task_${taskId}_start",
          "task_started",
          initialDelay: startTime.difference(now),
          inputData: {
            'taskId': taskId,
            'taskTitle': taskTitle,
            'type': 'start',
            'isArabic': isArabic,
          },
          constraints: Constraints(networkType: NetworkType.notRequired),
          existingWorkPolicy: ExistingWorkPolicy.replace,
        );
        print('✅ WorkManager start scheduled for: $taskTitle');
      } catch (e) {
        print('❌ Error scheduling WorkManager start: $e');
      }
    }

    // 3. انتهاء
    if (endTime.isAfter(now)) {
      try {
        await Workmanager().registerOneOffTask(
          "task_${taskId}_end",
          "task_ended",
          initialDelay: endTime.difference(now),
          inputData: {
            'taskId': taskId,
            'taskTitle': taskTitle,
            'type': 'end',
            'isArabic': isArabic,
          },
          constraints: Constraints(networkType: NetworkType.notRequired),
          existingWorkPolicy: ExistingWorkPolicy.replace,
        );
        print('✅ WorkManager end scheduled for: $taskTitle');
      } catch (e) {
        print('❌ Error scheduling WorkManager end: $e');
      }
    }
  }

  // ============ إلغاء مهام WorkManager ============
  Future<void> cancelWorkManagerForTask(String taskId) async {
    try {
      await Workmanager().cancelByUniqueName("task_${taskId}_reminder");
      await Workmanager().cancelByUniqueName("task_${taskId}_start");
      await Workmanager().cancelByUniqueName("task_${taskId}_end");
      print('🗑️ Cancelled WorkManager tasks for: $taskId');
    } catch (e) {
      print('❌ Error cancelling WorkManager: $e');
    }
  }

  // ============ جدولة إشعار واحد ============
  Future<void> _scheduleNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDate,
    String? payload,
    String? taskId,
  }) async {
    try {
      final tzTime = tz.TZDateTime.from(scheduledDate, tz.local);

      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDesc,
          importance: Importance.max,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(''),
        ),
      );

      await _localNotifications.zonedSchedule(
        id,
        title,
        body,
        tzTime,
        details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
      );

      final pending = await _localNotifications.pendingNotificationRequests();
      final isScheduled = pending.any((n) => n.id == id);
      print('📋 Notification $id scheduled: $isScheduled (at $scheduledDate)');

      await _saveNotificationToHistory(
        title: title,
        body: body,
        timestamp: scheduledDate,
        taskId: taskId,
      );
    } catch (e) {
      print('❌ Error scheduling notification $id: $e');
    }
  }

  // ============ عرض إشعار من workmanager (مع دعم اللغة + منع التكرار) ============
  Future<void> showTaskReminder({
    required String taskId,
    required String taskTitle,
    required bool isArabic,
    DateTime? scheduledTimestamp,
  }) async {
    final title = isArabic ? '🔔 تذكير بمهمة' : '🔔 Task Reminder';
    final body = isArabic
        ? 'مهمة "$taskTitle" ستبدأ بعد 10 دقائق.'
        : 'Task "$taskTitle" starts in 10 minutes.';

    final prefs = await SharedPreferences.getInstance();
    final history = prefs.getStringList('notification_history') ?? [];
    final isAlreadyShown = history.any((e) {
      try {
        final map = jsonDecode(e) as Map<String, dynamic>;
        return map['taskId'] == taskId && map['title'] == title;
      } catch (_) {
        return false;
      }
    });
    if (isAlreadyShown) {
      print('⏭️ Skipped duplicate reminder for task: $taskId');
      return;
    }

    await _showLocalNotification(
      title: title,
      body: body,
      taskId: taskId,
    );
  }

  Future<void> showTaskStarted({
    required String taskId,
    required String taskTitle,
    required bool isArabic,
    DateTime? scheduledTimestamp,
  }) async {
    final title = isArabic ? '▶️ حان وقت المهمة' : '▶️ Task Started';
    final body = isArabic
        ? 'مهمة "$taskTitle" قد بدأت الآن.'
        : 'Task "$taskTitle" has started now.';

    final prefs = await SharedPreferences.getInstance();
    final history = prefs.getStringList('notification_history') ?? [];
    final isAlreadyShown = history.any((e) {
      try {
        final map = jsonDecode(e) as Map<String, dynamic>;
        return map['taskId'] == taskId && map['title'] == title;
      } catch (_) {
        return false;
      }
    });
    if (isAlreadyShown) {
      print('⏭️ Skipped duplicate start for task: $taskId');
      return;
    }

    await _showLocalNotification(
      title: title,
      body: body,
      taskId: taskId,
    );
  }

  Future<void> showTaskEnded({
    required String taskId,
    required String taskTitle,
    required bool isArabic,
    DateTime? scheduledTimestamp,
  }) async {
    final title = isArabic ? '⏹️ انتهى وقت المهمة' : '⏹️ Task Time Ended';
    final body = isArabic
        ? 'انتهى وقت مهمة "$taskTitle". يرجى إكمالها أو تمديدها.'
        : 'Task "$taskTitle" time is up. Please complete or extend it.';

    final prefs = await SharedPreferences.getInstance();
    final history = prefs.getStringList('notification_history') ?? [];
    final isAlreadyShown = history.any((e) {
      try {
        final map = jsonDecode(e) as Map<String, dynamic>;
        return map['taskId'] == taskId && map['title'] == title;
      } catch (_) {
        return false;
      }
    });
    if (isAlreadyShown) {
      print('⏭️ Skipped duplicate end for task: $taskId');
      return;
    }

    await _showLocalNotification(
      title: title,
      body: body,
      taskId: taskId,
    );
  }

  // ============ تشخيص: طباعة الإشعارات المجدولة ============
  Future<void> debugPendingNotifications() async {
    try {
      final pending = await _localNotifications.pendingNotificationRequests();
      print('📋 Pending notifications: ${pending.length}');
      for (final n in pending) {
        print('  - ID: ${n.id}, Title: ${n.title}');
      }

      if (Platform.isAndroid) {
        final androidPlugin = _localNotifications
            .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final canSchedule = await androidPlugin?.canScheduleExactNotifications();
        print('🔔 Can schedule exact alarms: $canSchedule');

        final channels = await androidPlugin?.getNotificationChannels();
        print('📋 Notification channels: ${channels?.length ?? 0}');
        for (final c in channels ?? []) {
          print('  - Channel: ${c.id}, Importance: ${c.importance}');
        }
      }
    } catch (e) {
      print('❌ Error in debug: $e');
    }
  }

  // ============ إلغاء إشعارات مهمة معينة ============
  Future<void> cancelTaskNotifications(
      String taskId, {
        bool removeFromHistory = false,
      }) async {
    final baseId = taskId.hashCode;
    final reminderId = baseId + 1;
    final startId = baseId + 2;
    final endId = baseId + 3;

    await _localNotifications.cancel(reminderId);
    await _localNotifications.cancel(startId);
    await _localNotifications.cancel(endId);

    _scheduledHistoryTimers[reminderId]?.cancel();
    _scheduledHistoryTimers[startId]?.cancel();
    _scheduledHistoryTimers[endId]?.cancel();
    _scheduledHistoryTimers.remove(reminderId);
    _scheduledHistoryTimers.remove(startId);
    _scheduledHistoryTimers.remove(endId);

    // 👇 نلغي مهام WorkManager كمان
    await cancelWorkManagerForTask(taskId);

    if (removeFromHistory) {
      await _removeNotificationsFromHistory(taskId);
    }

    print('🗑️ Cancelled notifications for task: $taskId '
        '(removeFromHistory: $removeFromHistory)');
  }

  // ============ حذف إشعارات المهمة من السجل ============
  Future<void> _removeNotificationsFromHistory(String taskId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final List<String> history =
          prefs.getStringList('notification_history') ?? [];

      final filtered = history.where((e) {
        try {
          final map = jsonDecode(e) as Map<String, dynamic>;
          return map['taskId'] != taskId;
        } catch (_) {
          return true;
        }
      }).toList();

      await prefs.setStringList('notification_history', filtered);
      print('🗑️ Removed notifications for task: $taskId from history');
    } catch (e) {
      print('❌ Error removing notifications from history: $e');
    }
  }

  // ============ حذف الإشعارات المجدولة (اللي ما وصلت) لمهمة معينة ============
  Future<void> removeFutureTaskNotificationsFromHistory(String taskId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final List<String> history =
          prefs.getStringList('notification_history') ?? [];

      final now = DateTime.now().toIso8601String();

      final filtered = history.where((e) {
        try {
          final map = jsonDecode(e) as Map<String, dynamic>;
          final isSameTask = map['taskId'] == taskId;
          if (!isSameTask) return true;

          final ts = map['timestamp']?.toString() ?? '';
          return ts.compareTo(now) <= 0;
        } catch (_) {
          return true;
        }
      }).toList();

      await prefs.setStringList('notification_history', filtered);
      print('🗑️ Removed FUTURE notifications for task: $taskId from history');
    } catch (e) {
      print('❌ Error removing future notifications: $e');
    }
  }

  // ============ حذف إشعار الانتهاء بس من السجل ============
  Future<void> removeEndNotificationFromHistory(String taskId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final List<String> history =
          prefs.getStringList('notification_history') ?? [];

      final filtered = history.where((e) {
        try {
          final map = jsonDecode(e) as Map<String, dynamic>;
          final isSameTask = map['taskId'] == taskId;
          final isEndNotification =
          _isEndNotification(map['title']?.toString() ?? '');
          return !(isSameTask && isEndNotification);
        } catch (_) {
          return true;
        }
      }).toList();

      await prefs.setStringList('notification_history', filtered);
      print('🗑️ Removed END notification for task: $taskId from history');
    } catch (e) {
      print('❌ Error removing end notification: $e');
    }
  }

  bool _isEndNotification(String title) {
    return title.contains('⏹️') ||
        title.contains('انتهى وقت المهمة') ||
        title.contains('Task Time Ended');
  }

  // ============ إظهار إشعار "تم الإكمال" ============
  Future<void> showCompletionNotification({
    required String taskTitle,
    required bool isArabic,
    required bool completedBeforeEnd,
    String? taskId,
  }) async {
    final title = isArabic ? '✅ تم إنجاز المهمة' : '✅ Task Completed';
    final body = isArabic
        ? (completedBeforeEnd
        ? 'تم إنهاء مهمة "$taskTitle" قبل موعد انتهائها.'
        : 'تم إنهاء مهمة "$taskTitle".')
        : (completedBeforeEnd
        ? 'Task "$taskTitle" was completed before its end time.'
        : 'Task "$taskTitle" was completed.');

    await _showLocalNotification(
      title: title,
      body: body,
      taskId: taskId,
    );
  }

  // ============ مسح السجل بالكامل ============
  Future<void> clearHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('notification_history');
    print('🧹 Notification history cleared');
  }

  Future<void> cancelAllNotifications({bool keepHistory = true}) async {
    await _localNotifications.cancelAll();

    for (final timer in _scheduledHistoryTimers.values) {
      timer.cancel();
    }
    _scheduledHistoryTimers.clear();

    // 👇 نلغي كل مهام WorkManager
    try {
      await Workmanager().cancelAll();
      print('🗑️ All WorkManager tasks cancelled');
    } catch (e) {
      print('❌ Error cancelling WorkManager: $e');
    }

    if (!keepHistory) {
      await clearHistory();
    }

    print('🗑️ All notifications cancelled (keepHistory: $keepHistory)');
  }

  // ============ إعادة جدولة كل مهام المستخدم ============
  Future<void> rescheduleAllTasks({
    required List<dynamic> tasks,
    required bool isArabic,
    required bool notificationsEnabled,
  }) async {
    if (!notificationsEnabled) {
      print('⚠️ Notifications disabled, skipping reschedule');
      return;
    }

    await _localNotifications.cancelAll();

    int count = 0;
    for (final task in tasks) {
      try {
        final bool isCompleted = (task.isCompleted ?? false) as bool;
        if (isCompleted) continue;

        final DateTime taskDate = task.date as DateTime;
        if (taskDate.isBefore(DateTime.now().subtract(const Duration(days: 1)))) {
          continue;
        }

        await scheduleTaskNotifications(
          taskId: task.id as String,
          taskTitle: task.title as String,
          taskDate: taskDate,
          startTimeStr: task.startTime as String,
          endTimeStr: task.endTime as String,
          isArabic: isArabic,
        );
        count++;
      } catch (e) {
        print('❌ Error rescheduling task: $e');
      }
    }

    print('✅ Rescheduled $count tasks');
  }

  // ============ دوال مساعدة ============
  DateTime _parseTimeString(String timeStr, DateTime date) {
    try {
      final format = DateFormat('hh:mm a');
      final parsed = format.parse(timeStr);
      return DateTime(
          date.year, date.month, date.day, parsed.hour, parsed.minute);
    } catch (e) {
      return date;
    }
  }
}