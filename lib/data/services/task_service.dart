import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'notification_service.dart';
import '../models/task_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'package:intl/intl.dart';
import 'package:flutter/foundation.dart';

class TaskService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;

  // مسار مجموعة المهام للمستخدم الحالي: users/{userId}/tasks
  CollectionReference<Map<String, dynamic>>? _tasksCollection() {
    final user = _auth.currentUser;
    if (user == null) return null;
    return _firestore
        .collection('users')
        .doc(user.uid)
        .collection('tasks');
  }

  // ============ دوال مساعدة ============
  Future<bool> _isArabic() async {
    final prefs = await SharedPreferences.getInstance();
    final langCode = prefs.getString('locale') ?? 'system';
    if (langCode == 'ar') return true;
    if (langCode == 'en') return false;
    final deviceLang = Platform.localeName.split('_').first;
    return deviceLang == 'ar';
  }

  Future<bool> _notificationsEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('notifications_enabled') ?? true;
  }

  // ============ إضافة مهمة جديدة ============
  Future<void> addTask({
    required String title,
    required String description,
    required DateTime date,
    required String startTime,
    required String endTime,
    TaskPriority priority = TaskPriority.normal,
  }) async {
    final user = _auth.currentUser;
    if (user == null) throw Exception('User not logged in');

    final collection = _tasksCollection();
    if (collection == null) throw Exception('Collection not available');

    final task = TaskModel(
      id: '',
      userId: user.uid,
      title: title.trim(),
      description: description.trim(),
      date: date,
      startTime: startTime,
      endTime: endTime,
      isCompleted: false,
      createdAt: DateTime.now(),
      priority: priority,
    );

    final docRef = await collection.add(task.toMap());

    final isArabic = await _isArabic();
    final notificationsEnabled = await _notificationsEnabled();

    if (notificationsEnabled) {
      // 1. الجدولة الدقيقة (flutter_local_notifications)
      await NotificationService().scheduleTaskNotifications(
        taskId: docRef.id,
        taskTitle: title,
        taskDate: date,
        startTimeStr: startTime,
        endTimeStr: endTime,
        isArabic: isArabic,
      );

      // 2. الحل الاحتياطي (WorkManager)
      await NotificationService().scheduleWorkManagerForTask(
        taskId: docRef.id,
        taskTitle: title,
        taskDate: date,
        startTimeStr: startTime,
        endTimeStr: endTime,
        isArabic: isArabic,
      );
    } else {
      print('🔕 Notifications disabled - skipping scheduling');
    }
  }

  // ============ جلب المهام (Stream - مباشر) ============
  Stream<List<TaskModel>> getTasksStream() {
    final collection = _tasksCollection();
    if (collection == null) return const Stream.empty();

    return collection
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map((snapshot) => snapshot.docs
        .map((doc) => TaskModel.fromMap(doc.data(), doc.id))
        .toList());
  }

  // ============ جلب كل مهام المستخدم (Stream) ============
  Stream<List<TaskModel>> getAllTasksStream() {
    final collection = _tasksCollection();
    if (collection == null) return const Stream.empty();

    return collection
        .orderBy('date', descending: false)
        .snapshots()
        .map((snapshot) => snapshot.docs
        .map((doc) => TaskModel.fromMap(doc.data(), doc.id))
        .toList());
  }

  // ============ جلب مهام يوم معين ============
  Stream<List<TaskModel>> getTasksByDayStream(DateTime day) {
    final collection = _tasksCollection();
    if (collection == null) return const Stream.empty();

    final startOfDay = DateTime(day.year, day.month, day.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    return collection
        .where('date', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
        .where('date', isLessThan: Timestamp.fromDate(endOfDay))
        .orderBy('date')
        .snapshots()
        .map((snapshot) => snapshot.docs
        .map((doc) => TaskModel.fromMap(doc.data(), doc.id))
        .toList());
  }

  // ============ تحديث وقت وتاريخ المهمة ============
  Future<void> updateTaskDateTime({
    required String taskId,
    required DateTime newDate,
    required String newStartTime,
    required String newEndTime,
    required String taskTitle,
    bool isCompleted = false,
  }) async {
    final collection = _tasksCollection();
    if (collection == null) throw Exception('Collection not available');

    await collection.doc(taskId).update({
      'date': Timestamp.fromDate(newDate),
      'startTime': newStartTime,
      'endTime': newEndTime,
    });

    // إلغاء الإشعارات القديمة (بدون مسح السجل)
    await NotificationService().cancelTaskNotifications(taskId);

    // 👇 نمسح الإشعارات المجدولة القديمة (اللي ما وصلت) من السجل
    await NotificationService().removeFutureTaskNotificationsFromHistory(taskId);

    final notificationsEnabled = await _notificationsEnabled();
    if (notificationsEnabled && !isCompleted) {
      final isArabic = await _isArabic();

      // 1. الجدولة الدقيقة
      await NotificationService().scheduleTaskNotifications(
        taskId: taskId,
        taskTitle: taskTitle,
        taskDate: newDate,
        startTimeStr: newStartTime,
        endTimeStr: newEndTime,
        isArabic: isArabic,
      );

      // 2. الحل الاحتياطي
      await NotificationService().scheduleWorkManagerForTask(
        taskId: taskId,
        taskTitle: taskTitle,
        taskDate: newDate,
        startTimeStr: newStartTime,
        endTimeStr: newEndTime,
        isArabic: isArabic,
      );
    }
  }

  // ============ تحديث المهمة كاملة ============
  Future<void> updateFullTask({
    required String taskId,
    required String title,
    required String description,
    required DateTime date,
    required String startTime,
    required String endTime,
    TaskPriority priority = TaskPriority.normal,
    bool? isCompleted, // 👈 اختياري (بس ما رح نستخدمه من Dialog)
  }) async {
    final collection = _tasksCollection();
    if (collection == null) throw Exception('Collection not available');

    await collection.doc(taskId).update({
      'title': title.trim(),
      'description': description.trim(),
      'date': Timestamp.fromDate(date),
      'startTime': startTime,
      'endTime': endTime,
      'priority': priority.key,
    });

    // 👇 نقرأ isCompleted من Firestore دايماً (المصدر الموثوق)
    bool completed = isCompleted ?? false;
    if (isCompleted == null) {
      final doc = await collection.doc(taskId).get();
      if (doc.exists) {
        completed = (doc.data()?['isCompleted'] ?? false) as bool;
      }
    }

    // إلغاء الإشعارات القديمة (بدون مسح السجل)
    await NotificationService().cancelTaskNotifications(taskId);

    // 👇 نمسح الإشعارات المجدولة القديمة (اللي ما وصلت) من السجل
    await NotificationService().removeFutureTaskNotificationsFromHistory(taskId);

    final notificationsEnabled = await _notificationsEnabled();
    if (notificationsEnabled && !completed) {
      final isArabic = await _isArabic();

      // 1. الجدولة الدقيقة
      await NotificationService().scheduleTaskNotifications(
        taskId: taskId,
        taskTitle: title,
        taskDate: date,
        startTimeStr: startTime,
        endTimeStr: endTime,
        isArabic: isArabic,
      );

      // 2. الحل الاحتياطي
      await NotificationService().scheduleWorkManagerForTask(
        taskId: taskId,
        taskTitle: title,
        taskDate: date,
        startTimeStr: startTime,
        endTimeStr: endTime,
        isArabic: isArabic,
      );
      print('🔄 Task updated → notifications rescheduled');
    } else {
      print('🔕 Task is completed → notifications NOT rescheduled');
    }
  }

  // ============ تحديث مهمة ============
  Future<void> updateTask(TaskModel task) async {
    final collection = _tasksCollection();
    if (collection == null) throw Exception('Collection not available');

    await collection.doc(task.id).update(task.toMap());
  }

  // ============ حذف مهمة ============
  Future<void> deleteTask(String taskId) async {
    final collection = _tasksCollection();
    if (collection == null) throw Exception('Collection not available');

    // إلغاء الإشعارات + مسح السجل (لأن المهمة انحذفت نهائياً)
    await NotificationService().cancelTaskNotifications(
      taskId,
      removeFromHistory: true,
    );
    await collection.doc(taskId).delete();
  }

  // ============ تبديل حالة الإكمال ============
  Future<void> toggleComplete(String taskId, bool isCompleted) async {
    final collection = _tasksCollection();
    if (collection == null) throw Exception('Collection not available');

    await collection.doc(taskId).update({'isCompleted': isCompleted});

    if (isCompleted) {
      // 1. جلب بيانات المهمة
      final doc = await collection.doc(taskId).get();
      final task = doc.exists ? TaskModel.fromMap(doc.data()!, doc.id) : null;
      final taskTitle = task?.title ?? '';

      // 2. إلغاء كل الإشعارات المجدولة (بدون مسح السجل)
      await NotificationService().cancelTaskNotifications(taskId);

      // 3. تحديد إذا الإكمال صار قبل وقت الانتهاء
      bool completedBeforeEnd = false;
      if (task != null) {
        try {
          final endDateTime = _parseTimeString(task.endTime, task.date);
          completedBeforeEnd = DateTime.now().isBefore(endDateTime);
        } catch (e) {
          debugPrint('❌ Error parsing end time: $e');
          completedBeforeEnd = false;
        }
      }

      // 4. إذا الإكمال قبل الموعد → امسح إشعار الانتهاء من السجل
      if (completedBeforeEnd) {
        await NotificationService().removeEndNotificationFromHistory(taskId);
        print('✅ Task completed BEFORE end → end notification removed');
      } else {
        print('✅ Task completed AT/AFTER end → end notification kept');
      }

      // 5. إظهار إشعار "تم الإكمال" دايماً (إذا الإشعارات مفعلة)
      final notificationsEnabled = await _notificationsEnabled();
      if (notificationsEnabled) {
        final isArabic = await _isArabic();
        await NotificationService().showCompletionNotification(
          taskTitle: taskTitle,
          isArabic: isArabic,
          completedBeforeEnd: completedBeforeEnd,
          taskId: taskId,
        );
        print('✅ Completion notification shown');
      } else {
        print('🔕 Notifications disabled - completion notification skipped');
      }
    } else {
      // ✅ إذا رجعت غير مكتملة → أعد الجدولة (إذا الإشعارات مفعلة)
      final notificationsEnabled = await _notificationsEnabled();
      if (notificationsEnabled) {
        final doc = await collection.doc(taskId).get();
        if (doc.exists) {
          final task = TaskModel.fromMap(doc.data()!, doc.id);
          final isArabic = await _isArabic();

          // 1. الجدولة الدقيقة
          await NotificationService().scheduleTaskNotifications(
            taskId: task.id,
            taskTitle: task.title,
            taskDate: task.date,
            startTimeStr: task.startTime,
            endTimeStr: task.endTime,
            isArabic: isArabic,
          );

          // 2. الحل الاحتياطي
          await NotificationService().scheduleWorkManagerForTask(
            taskId: task.id,
            taskTitle: task.title,
            taskDate: task.date,
            startTimeStr: task.startTime,
            endTimeStr: task.endTime,
            isArabic: isArabic,
          );
          print('🔄 Task marked incomplete → notifications rescheduled');
        }
      }
    }
  }

  // ============ فحص تعارض المواعيد ============
  /// بترجع `true` إذا في تعارض مع مهمة تانية بنفس التاريخ
  Future<bool> hasTimeConflict({
    required DateTime date,
    required String startTime,
    required String endTime,
    String? excludeTaskId, // نستثني المهمة الحالية (عند التعديل)
  }) async {
    final collection = _tasksCollection();
    if (collection == null) return false;

    final startOfDay = DateTime(date.year, date.month, date.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));

    final snapshot = await collection
        .where('date', isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
        .where('date', isLessThan: Timestamp.fromDate(endOfDay))
        .get();

    final newStart = _parseTimeString(startTime, date);
    final newEnd = _parseTimeString(endTime, date);

    for (final doc in snapshot.docs) {
      if (excludeTaskId != null && doc.id == excludeTaskId) continue;

      final data = doc.data();
      final isCompleted = (data['isCompleted'] ?? false) as bool;
      if (isCompleted) continue; // نتخطى المهام المكتملة

      final taskDate = (data['date'] as Timestamp).toDate();
      final oldStart = _parseTimeString(data['startTime'] ?? '', taskDate);
      final oldEnd = _parseTimeString(data['endTime'] ?? '', taskDate);

      // 👇 فحص التعارض
      if (newStart.isBefore(oldEnd) && newEnd.isAfter(oldStart)) { //||
         // newStart.isBefore(oldStart) && newEnd.isBefore(oldEnd) ||
         // newStart.isBefore(oldStart) && newEnd.isAfter(oldEnd) ||
        return true; // في تعارض
      }
    }

    return false; // ما في تعارض
  }

// ============ دالة مساعدة: تحويل وقت نصي إلى DateTime ============
  DateTime _parseTimeString(String timeStr, DateTime date) {
    try {
      final format = DateFormat('hh:mm a');
      final parsed = format.parse(timeStr);
      return DateTime(
          date.year, date.month, date.day, parsed.hour, parsed.minute);
    } catch (e) {
      debugPrint('❌ Error parsing time: $e');
      return date;
    }
  }

  // ============ إعادة جدولة كل مهام المستخدم ============
  /// تُستدعى من الإعدادات عند تفعيل الإشعارات
  Future<void> rescheduleAllTasksForCurrentUser() async {
    final collection = _tasksCollection();
    if (collection == null) {
      print('❌ No collection available');
      return;
    }

    final notificationsEnabled = await _notificationsEnabled();
    if (!notificationsEnabled) {
      print('🔕 Notifications disabled - skipping reschedule');
      return;
    }

    final snapshot = await collection.get();
    final tasks = snapshot.docs
        .map((doc) => TaskModel.fromMap(doc.data(), doc.id))
        .toList();

    final isArabic = await _isArabic();

    await NotificationService().rescheduleAllTasks(
      tasks: tasks,
      isArabic: isArabic,
      notificationsEnabled: notificationsEnabled,
    );

    // 👇 نعيد جدولة WorkManager لكل مهمة
    for (final task in tasks) {
      if (task.isCompleted) continue;
      await NotificationService().scheduleWorkManagerForTask(
        taskId: task.id,
        taskTitle: task.title,
        taskDate: task.date,
        startTimeStr: task.startTime,
        endTimeStr: task.endTime,
        isArabic: isArabic,
      );
    }

    print('✅ Rescheduled ${tasks.length} tasks for current user');
  }
}