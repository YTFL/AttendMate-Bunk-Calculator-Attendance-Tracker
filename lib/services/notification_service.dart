import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../features/attendance/attendance_model.dart';
import '../features/subject/subject_model.dart';
import 'package:workmanager/workmanager.dart';
import 'database_service.dart';

class AttendanceAction {
  final String subjectId;
  final DateTime date;
  final AttendanceStatus status;
  final String? slotKey;
  final int? notificationId;

  AttendanceAction({
    required this.subjectId,
    required this.date,
    required this.status,
    this.slotKey,
    this.notificationId,
  });
}

class NavigationEvent {
  final String route;

  NavigationEvent({required this.route});
}

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  static const String actionPortName = 'attendance_action_port';

  factory NotificationService() => _instance;

  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final StreamController<AttendanceAction> _actionController =
      StreamController<AttendanceAction>.broadcast();
  final StreamController<NavigationEvent> _navigationController =
      StreamController<NavigationEvent>.broadcast();
  bool _initialized = false;
  final Set<int> _scheduledNotifications = {};
  final Map<int, String> _payloadMap = {}; // Store payloads by notification ID

  Stream<AttendanceAction> get actionStream => _actionController.stream;
  Stream<NavigationEvent> get navigationStream => _navigationController.stream;

  Future<void> init() async {
    if (_initialized) {
      return;
    }

    const androidSettings = AndroidInitializationSettings('icon_noti');
    const initSettings = InitializationSettings(android: androidSettings);

    await _plugin.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: _handleNotificationResponse,
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );

    await _requestAndroidPermission();
    await _configureLocalTimeZone();

    _initialized = true;
  }

  Future<void> scheduleForSubjects(List<Subject> subjects) async {
    await init();
    await _plugin.cancelAll();
    _scheduledNotifications.clear();
    _payloadMap.clear();

    final scheduleMode = await _androidScheduleMode();

    // Load semester bounds so notifications are never scheduled after semester ends
    // (or before it starts).
    final semester = await DatabaseService().loadSemester();
    final DateTime? semesterStartDate = semester != null
        ? DateTime(semester.startDate.year, semester.startDate.month, semester.startDate.day)
        : null;
    final DateTime? semesterEndDate = semester != null
        ? DateTime(semester.endDate.year, semester.endDate.month, semester.endDate.day)
        : null;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    if (semesterEndDate != null && today.isAfter(semesterEndDate)) {
      // Cancel any pending geofence checks queued for today before the semester ended.
      for (final subject in subjects) {
        for (final slot in subject.schedule) {
          final taskKey = getGeofenceTaskKey(subject.id, slot.slotKey, today);
          try {
            await Workmanager().cancelByUniqueName(taskKey);
          } catch (_) {}
        }
      }
      return;
    }

    // Load all attendance records to check what's already marked
    final existingAttendance = await DatabaseService().loadAttendance();
    final locations = await DatabaseService().loadLocations();
    final locationMap = {for (final l in locations) l.id: l};

    for (final subject in subjects) {
      for (final slot in subject.schedule) {
        // --- 1. Schedule Pre-Class Notification (5 minutes before class starts) ---
        // Always schedule pre-class reminder regardless of marked attendance,
        // so the user still receives classroom room & block details.
        final preClassTime = _nextPreClassInstanceOfSlot(
          slot,
          existingAttendance: existingAttendance,
          subjectId: subject.id,
          minutesBefore: 5,
          semesterStartDate: semesterStartDate,
          semesterEndDate: semesterEndDate,
        );
        if (preClassTime != null) {
          final preClassNotificationId = getPreClassNotificationId(subject.id, slot);
          if (!_scheduledNotifications.contains(preClassNotificationId)) {
            final scheduleDateOnly = DateTime(preClassTime.year, preClassTime.month, preClassTime.day);
            final displayName = subject.acronym ?? subject.name;
            final locId = subject.getEffectiveLocationId(slot);
            final locConfig = locId != null ? locationMap[locId] : null;
            final roomName = subject.getEffectiveRoom(slot) ?? locConfig?.name;
            final blockName = subject.getEffectiveBlock(slot) ?? locConfig?.block;
            final preClassTitle = _formatPreClassTitle(
              subjectName: displayName,
              room: roomName,
              block: blockName,
            );

            final preClassPayload = jsonEncode({
              'type': 'pre_class',
              'subjectId': subject.id,
              'date': scheduleDateOnly.toIso8601String(),
              'slotKey': slot.slotKey,
            });

            try {
              await _plugin.zonedSchedule(
                id: preClassNotificationId,
                title: preClassTitle,
                body: null,
                scheduledDate: preClassTime,
                notificationDetails: _preClassNotificationDetails(),
                androidScheduleMode: scheduleMode,
                payload: preClassPayload,
              );
              _scheduledNotifications.add(preClassNotificationId);
              _payloadMap[preClassNotificationId] = preClassPayload;
            } catch (e) {
              // Silently fail - notification scheduling error
            }
          }
        }

        // --- 2. Schedule End-Of-Class Notification (at class end) ---
        // Automatically skips marked occurrences (e.g. today) and schedules the next unmarked occurrence.
        final scheduleTime = _nextInstanceOfSlot(
          slot,
          existingAttendance: existingAttendance,
          subjectId: subject.id,
          semesterStartDate: semesterStartDate,
          semesterEndDate: semesterEndDate,
        );
        if (scheduleTime == null) {
          continue;
        }
        final notificationId = getEndOfClassNotificationId(subject.id, slot);
        
        // Skip if already scheduled in this session
        if (_scheduledNotifications.contains(notificationId)) {
          continue;
        }

        final scheduleDateOnly = DateTime(scheduleTime.year, scheduleTime.month, scheduleTime.day);

        final displayName = subject.acronym ?? '';

        final payload = jsonEncode({
          'subjectId': subject.id,
          'date': scheduleDateOnly.toIso8601String(),
          'slotKey': slot.slotKey,
        });

        try {
          await _plugin.zonedSchedule(
            id: notificationId,
            title: 'Mark attendance',
            body: 'Class ended: $displayName',
            scheduledDate: scheduleTime,
            notificationDetails: _notificationDetails(),
            androidScheduleMode: scheduleMode,
            payload: payload,
          );
          _scheduledNotifications.add(notificationId);
          _payloadMap[notificationId] = payload; // Store payload for action handling

          // Queue background geofence check if an effective location is configured (class-wise or subject-wise)
          final effectiveLocationId = subject.getEffectiveLocationId(slot);
          if (effectiveLocationId != null) {
            final now = DateTime.now();
            final isToday = scheduleDateOnly.year == now.year &&
                scheduleDateOnly.month == now.month &&
                scheduleDateOnly.day == now.day;

            if (isToday) {
              final startDateTime = DateTime(
                scheduleDateOnly.year,
                scheduleDateOnly.month,
                scheduleDateOnly.day,
                slot.startTime.hour,
                slot.startTime.minute,
              );
              final geofenceCheckTime = startDateTime.add(const Duration(minutes: 5));
              Duration delay = geofenceCheckTime.difference(now);
              if (delay.isNegative) {
                delay = Duration.zero;
              }

              final classEnd = DateTime(
                scheduleDateOnly.year,
                scheduleDateOnly.month,
                scheduleDateOnly.day,
                slot.endTime.hour,
                slot.endTime.minute,
              );

              if (now.isBefore(classEnd)) {
                final taskKey = 'geofence_${subject.id}_${slot.slotKey}_${scheduleDateOnly.millisecondsSinceEpoch}';
                try {
                  await DatabaseService().logAppEvent(
                    tag: 'NotificationService',
                    message: 'Registering geofenceCheckTask for "${subject.name}" ($taskKey) with locationId: $effectiveLocationId, delay: $delay',
                  );
                  await Workmanager().registerOneOffTask(
                    taskKey,
                    'geofenceCheckTask',
                    initialDelay: delay,
                    inputData: {
                      'subjectId': subject.id,
                      'locationId': effectiveLocationId,
                      'date': scheduleDateOnly.toIso8601String(),
                      'slotKey': slot.slotKey,
                      'subjectName': subject.name,
                      'notificationId': notificationId,
                    },
                    existingWorkPolicy: ExistingWorkPolicy.replace,
                    constraints: Constraints(
                      networkType: NetworkType.notRequired,
                      requiresBatteryNotLow: false,
                      requiresCharging: false,
                      requiresDeviceIdle: false,
                      requiresStorageNotLow: false,
                    ),
                  );
                } catch (e) {
                  debugPrint('Failed to register Workmanager task: $e');
                  await DatabaseService().logAppEvent(
                    tag: 'NotificationService',
                    message: 'Failed to register Workmanager task for "${subject.name}": $e',
                    level: 'ERROR',
                  );
                }
              } else {
                await DatabaseService().logAppEvent(
                  tag: 'NotificationService',
                  message: 'Skipped registering geofenceCheckTask for "${subject.name}": today\'s class has already ended.',
                  level: 'WARNING',
                );
              }
            }
          }
        } catch (e) {
          // Silently fail - notification scheduling error
        }
      }
    }
  }

  /// Checks if a class slot for a subject on a specific date is already marked
  /// as present (attended), absent, holiday (cancelled), or planned absent.
  bool isClassAlreadyMarked({
    required List<Attendance> existingAttendance,
    required String subjectId,
    required DateTime date,
    required String? slotKey,
  }) {
    final dateOnly = DateTime(date.year, date.month, date.day);

    // 1. Get all records for this specific date
    final recordsForDay = existingAttendance.where((record) =>
        DateTime(record.date.year, record.date.month, record.date.day) == dateOnly
    ).toList();

    if (recordsForDay.isEmpty) {
      return false;
    }

    // 2. Check if the entire day is marked as a holiday
    // (A day is a holiday if records exist for the day and all are cancelled)
    final isDayHoliday = recordsForDay.isNotEmpty &&
        recordsForDay.every((record) => record.status == AttendanceStatus.cancelled);
    if (isDayHoliday) {
      return true;
    }

    // 3. Check if there's any record for this specific subject on this date
    final subjectRecords = recordsForDay.where((record) => record.subjectId == subjectId).toList();
    if (subjectRecords.isEmpty) {
      return false;
    }

    final cleanSlotKey = slotKey ?? '';

    return subjectRecords.any((record) {
      final recordSlotKey = record.slotKey ?? '';

      // A record applies to this slot if:
      // - slotKey matches exactly
      // - record's slotKey is empty/null (applies to all slots of the subject on that day)
      // - cleanSlotKey is empty/null
      final isSlotMatch = recordSlotKey == cleanSlotKey ||
          recordSlotKey.isEmpty ||
          cleanSlotKey.isEmpty;

      if (!isSlotMatch) {
        return false;
      }

      // Check if status is present (attended), absent, holiday (cancelled), or plannedAbsent
      return record.status == AttendanceStatus.attended ||
          record.status == AttendanceStatus.absent ||
          record.status == AttendanceStatus.cancelled ||
          record.status == AttendanceStatus.plannedAbsent;
    });
  }

    /// Checks if a class slot for a subject on a specific date is marked as absent or holiday (cancelled/plannedAbsent).
  /// Classes that are unmarked or marked present (attended) return false so reminders are KEPT.
  bool isClassMarkedAbsentOrHoliday({
    required List<Attendance> existingAttendance,
    required String subjectId,
    required DateTime date,
    required String? slotKey,
  }) {
    final dateOnly = DateTime(date.year, date.month, date.day);

    final recordsForDay = existingAttendance.where((record) =>
        DateTime(record.date.year, record.date.month, record.date.day) == dateOnly
    ).toList();

    if (recordsForDay.isEmpty) {
      return false;
    }

    final isDayHoliday = recordsForDay.isNotEmpty &&
        recordsForDay.every((record) => record.status == AttendanceStatus.cancelled);
    if (isDayHoliday) {
      return true;
    }

    final subjectRecords = recordsForDay.where((record) => record.subjectId == subjectId).toList();
    if (subjectRecords.isEmpty) {
      return false;
    }

    final cleanSlotKey = slotKey ?? '';

    return subjectRecords.any((record) {
      final recordSlotKey = record.slotKey ?? '';
      final isSlotMatch = recordSlotKey == cleanSlotKey ||
          recordSlotKey.isEmpty ||
          cleanSlotKey.isEmpty;

      if (!isSlotMatch) {
        return false;
      }

      return record.status == AttendanceStatus.absent ||
          record.status == AttendanceStatus.cancelled ||
          record.status == AttendanceStatus.plannedAbsent;
    });
  }

  NotificationDetails _notificationDetails() {
    const androidDetails = AndroidNotificationDetails(
      'attendance_reminders',
      'Attendance reminders',
      channelDescription: 'Reminders to mark attendance after class ends',
      importance: Importance.max,
      priority: Priority.high,
      icon: 'icon_noti',
      enableVibration: true,
      enableLights: true,
      playSound: true,
      actions: [
        AndroidNotificationAction(
          'mark_present',
          'Mark present',
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          'mark_absent',
          'Mark absent',
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );

    return const NotificationDetails(android: androidDetails);
  }

  @visibleForTesting
  DateTime? findNextInstanceOfSlot(
    TimeSlot slot, {
    required DateTime now,
    List<Attendance>? existingAttendance,
    String? subjectId,
    DateTime? semesterStartDate,
    DateTime? semesterEndDate,
  }) {
    final today = DateTime(now.year, now.month, now.day);
    final normalizedStart = semesterStartDate != null
        ? DateTime(semesterStartDate.year, semesterStartDate.month, semesterStartDate.day)
        : null;
    final normalizedEnd = semesterEndDate != null
        ? DateTime(semesterEndDate.year, semesterEndDate.month, semesterEndDate.day)
        : null;

    if (normalizedEnd != null && today.isAfter(normalizedEnd)) {
      return null;
    }

    if (slot.specificDate != null) {
      final scheduledDate = normalizeDate(slot.specificDate)!;
      if (scheduledDate.isBefore(today)) {
        return null;
      }
      if (normalizedStart != null && scheduledDate.isBefore(normalizedStart)) {
        return null;
      }
      if (normalizedEnd != null && scheduledDate.isAfter(normalizedEnd)) {
        return null;
      }

      final scheduledEnd = DateTime(
        scheduledDate.year,
        scheduledDate.month,
        scheduledDate.day,
        slot.endTime.hour,
        slot.endTime.minute,
      );

      if (now.isAfter(scheduledEnd)) {
        return null;
      }

      if (existingAttendance != null && subjectId != null) {
        final isMarked = isClassAlreadyMarked(
          existingAttendance: existingAttendance,
          subjectId: subjectId,
          date: scheduledDate,
          slotKey: slot.slotKey,
        );
        if (isMarked) {
          return null;
        }
      }

      return scheduledEnd;
    }

    for (int dayOffset = 0; dayOffset <= 370; dayOffset++) {
      final candidateDateTime = now.add(Duration(days: dayOffset));
      final candidateDate = DateTime(
        candidateDateTime.year,
        candidateDateTime.month,
        candidateDateTime.day,
      );

      if (normalizedEnd != null && candidateDate.isAfter(normalizedEnd)) {
        break;
      }
      if (normalizedStart != null && candidateDate.isBefore(normalizedStart)) {
        continue;
      }

      if (!slot.occursOnDate(candidateDate)) {
        continue;
      }

      final candidateEnd = DateTime(
        candidateDate.year,
        candidateDate.month,
        candidateDate.day,
        slot.endTime.hour,
        slot.endTime.minute,
      );

      if (dayOffset == 0 && now.isAfter(candidateEnd)) {
        continue;
      }

      if (existingAttendance != null && subjectId != null) {
        final isMarked = isClassAlreadyMarked(
          existingAttendance: existingAttendance,
          subjectId: subjectId,
          date: candidateDate,
          slotKey: slot.slotKey,
        );
        if (isMarked) {
          continue;
        }
      }

      return candidateEnd;
    }

    return null;
  }

  tz.TZDateTime? _nextInstanceOfSlot(
    TimeSlot slot, {
    List<Attendance>? existingAttendance,
    String? subjectId,
    DateTime? semesterStartDate,
    DateTime? semesterEndDate,
  }) {
    final now = tz.TZDateTime.now(tz.local);
    final next = findNextInstanceOfSlot(
      slot,
      now: DateTime(now.year, now.month, now.day, now.hour, now.minute, now.second),
      existingAttendance: existingAttendance,
      subjectId: subjectId,
      semesterStartDate: semesterStartDate,
      semesterEndDate: semesterEndDate,
    );
    if (next == null) return null;
    return tz.TZDateTime(
      tz.local,
      next.year,
      next.month,
      next.day,
      next.hour,
      next.minute,
    );
  }

  NotificationDetails _preClassNotificationDetails() {
    const androidDetails = AndroidNotificationDetails(
      'pre_class_reminders',
      'Upcoming Class Reminders',
      channelDescription: 'Reminders 5 minutes before class displaying classroom block and room number in title',
      importance: Importance.max,
      priority: Priority.high,
      icon: 'icon_noti',
      enableVibration: true,
      enableLights: true,
      playSound: true,
    );

    return const NotificationDetails(android: androidDetails);
  }

  @visibleForTesting
  DateTime? findNextPreClassInstanceOfSlot(
    TimeSlot slot, {
    required DateTime now,
    List<Attendance>? existingAttendance,
    String? subjectId,
    int minutesBefore = 5,
    DateTime? semesterStartDate,
    DateTime? semesterEndDate,
  }) {
    final today = DateTime(now.year, now.month, now.day);
    final normalizedStart = semesterStartDate != null
        ? DateTime(semesterStartDate.year, semesterStartDate.month, semesterStartDate.day)
        : null;
    final normalizedEnd = semesterEndDate != null
        ? DateTime(semesterEndDate.year, semesterEndDate.month, semesterEndDate.day)
        : null;

    if (normalizedEnd != null && today.isAfter(normalizedEnd)) {
      return null;
    }

    if (slot.specificDate != null) {
      final scheduledDate = normalizeDate(slot.specificDate)!;
      if (scheduledDate.isBefore(today)) {
        return null;
      }
      if (normalizedStart != null && scheduledDate.isBefore(normalizedStart)) {
        return null;
      }
      if (normalizedEnd != null && scheduledDate.isAfter(normalizedEnd)) {
        return null;
      }

      final classStart = DateTime(
        scheduledDate.year,
        scheduledDate.month,
        scheduledDate.day,
        slot.startTime.hour,
        slot.startTime.minute,
      );

      final preClassTime = classStart.subtract(Duration(minutes: minutesBefore));

      if (now.isAfter(preClassTime)) {
        return null;
      }

      if (existingAttendance != null && subjectId != null) {
        final isExcluded = isClassMarkedAbsentOrHoliday(
          existingAttendance: existingAttendance,
          subjectId: subjectId,
          date: scheduledDate,
          slotKey: slot.slotKey,
        );
        if (isExcluded) {
          return null;
        }
      }

      return preClassTime;
    }

    for (int dayOffset = 0; dayOffset <= 370; dayOffset++) {
      final candidateDateTime = now.add(Duration(days: dayOffset));
      final candidateDate = DateTime(
        candidateDateTime.year,
        candidateDateTime.month,
        candidateDateTime.day,
      );

      if (normalizedEnd != null && candidateDate.isAfter(normalizedEnd)) {
        break;
      }
      if (normalizedStart != null && candidateDate.isBefore(normalizedStart)) {
        continue;
      }

      if (!slot.occursOnDate(candidateDate)) {
        continue;
      }

      final classStart = DateTime(
        candidateDate.year,
        candidateDate.month,
        candidateDate.day,
        slot.startTime.hour,
        slot.startTime.minute,
      );

      final preClassTime = classStart.subtract(Duration(minutes: minutesBefore));

      if (preClassTime.isBefore(now)) {
        continue;
      }

      if (existingAttendance != null && subjectId != null) {
        final isExcluded = isClassMarkedAbsentOrHoliday(
          existingAttendance: existingAttendance,
          subjectId: subjectId,
          date: candidateDate,
          slotKey: slot.slotKey,
        );
        if (isExcluded) {
          continue;
        }
      }

      return preClassTime;
    }

    return null;
  }

  tz.TZDateTime? _nextPreClassInstanceOfSlot(
    TimeSlot slot, {
    List<Attendance>? existingAttendance,
    String? subjectId,
    int minutesBefore = 5,
    DateTime? semesterStartDate,
    DateTime? semesterEndDate,
  }) {
    final now = tz.TZDateTime.now(tz.local);
    final next = findNextPreClassInstanceOfSlot(
      slot,
      now: DateTime(now.year, now.month, now.day, now.hour, now.minute, now.second),
      existingAttendance: existingAttendance,
      subjectId: subjectId,
      minutesBefore: minutesBefore,
      semesterStartDate: semesterStartDate,
      semesterEndDate: semesterEndDate,
    );
    if (next == null) return null;
    return tz.TZDateTime(
      tz.local,
      next.year,
      next.month,
      next.day,
      next.hour,
      next.minute,
    );
  }

  int getPreClassNotificationIdFromSlotKey(String subjectId, String slotKey) {
    return _stableId('pre-$subjectId-$slotKey');
  }

  int getEndOfClassNotificationIdFromSlotKey(String subjectId, String slotKey) {
    return _stableId('end-$subjectId-$slotKey');
  }

  int getPreClassNotificationId(String subjectId, TimeSlot slot) {
    return getPreClassNotificationIdFromSlotKey(subjectId, slot.slotKey);
  }

  int getEndOfClassNotificationId(String subjectId, TimeSlot slot) {
    return getEndOfClassNotificationIdFromSlotKey(subjectId, slot.slotKey);
  }

  String getGeofenceTaskKey(String subjectId, String slotKey, DateTime date) {
    final dateOnly = DateTime(date.year, date.month, date.day);
    return 'geofence_${subjectId}_${slotKey}_${dateOnly.millisecondsSinceEpoch}';
  }

  int _preClassNotificationId(String subjectId, TimeSlot slot) =>
      getPreClassNotificationId(subjectId, slot);

  int _notificationId(String subjectId, TimeSlot slot) =>
      getEndOfClassNotificationId(subjectId, slot);

  /// Cancels only the end-of-class reminder and any pending background geofence check
  /// for a specific subject slot on a specific date.
  /// Pre-class reminders are deliberately kept active so the user receives room/location info.
  Future<void> cancelEndOfClassReminder({
    required String subjectId,
    required DateTime date,
    String? slotKey,
  }) async {
    try {
      if (slotKey != null && slotKey.isNotEmpty) {
        final notifId = getEndOfClassNotificationIdFromSlotKey(subjectId, slotKey);
        await _plugin.cancel(id: notifId);
        _scheduledNotifications.remove(notifId);
        _payloadMap.remove(notifId);

        final taskKey = getGeofenceTaskKey(subjectId, slotKey, date);
        try {
          await Workmanager().cancelByUniqueName(taskKey);
        } catch (_) {}
      } else {
        // If slotKey is not specified, cancel for all slots of this subject occurring on date
        final subjects = await DatabaseService().loadSubjects();
        Subject? targetSubject;
        for (final s in subjects) {
          if (s.id == subjectId) {
            targetSubject = s;
            break;
          }
        }
        if (targetSubject != null) {
          for (final slot in targetSubject.schedule) {
            if (slot.occursOnDate(date)) {
              final notifId = getEndOfClassNotificationId(subjectId, slot);
              await _plugin.cancel(id: notifId);
              _scheduledNotifications.remove(notifId);
              _payloadMap.remove(notifId);

              final taskKey = getGeofenceTaskKey(subjectId, slot.slotKey, date);
              try {
                await Workmanager().cancelByUniqueName(taskKey);
              } catch (_) {}
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error canceling end-of-class reminder: $e');
    }
  }

  /// Cancels all scheduled reminders (both pre-class and end-of-class) for a deleted subject.
    /// Cancels only the pre-class reminder (room/block notification) for a specific subject slot on a date.
  Future<void> cancelPreClassReminder({
    required String subjectId,
    required DateTime date,
    String? slotKey,
  }) async {
    try {
      if (slotKey != null && slotKey.isNotEmpty) {
        final preId = getPreClassNotificationIdFromSlotKey(subjectId, slotKey);
        await _plugin.cancel(id: preId);
        _scheduledNotifications.remove(preId);
        _payloadMap.remove(preId);
      } else {
        final subjects = await DatabaseService().loadSubjects();
        Subject? targetSubject;
        for (final s in subjects) {
          if (s.id == subjectId) {
            targetSubject = s;
            break;
          }
        }
        if (targetSubject != null) {
          for (final slot in targetSubject.schedule) {
            if (slot.occursOnDate(date)) {
              final preId = getPreClassNotificationId(subjectId, slot);
              await _plugin.cancel(id: preId);
              _scheduledNotifications.remove(preId);
              _payloadMap.remove(preId);
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error canceling pre-class reminder: ');
    }
  }

  Future<void> cancelAllRemindersForSubject(Subject subject) async {
    try {
      for (final slot in subject.schedule) {
        final preId = getPreClassNotificationId(subject.id, slot);
        final endId = getEndOfClassNotificationId(subject.id, slot);
        await _plugin.cancel(id: preId);
        await _plugin.cancel(id: endId);
        _scheduledNotifications.remove(preId);
        _scheduledNotifications.remove(endId);
        _payloadMap.remove(preId);
        _payloadMap.remove(endId);
      }
    } catch (e) {
      debugPrint('Error canceling reminders for subject ${subject.id}: $e');
    }
  }

  String _formatPreClassTitle({
    required String subjectName,
    required String? room,
    required String? block,
  }) {
    final cleanRoom = room?.trim();
    final cleanBlock = block?.trim();

    String locationPart = '';

    String formattedRoom = '';
    if (cleanRoom != null && cleanRoom.isNotEmpty) {
      if (RegExp(r'\b(room|lab|hall|auditorium)\b', caseSensitive: false).hasMatch(cleanRoom)) {
        formattedRoom = cleanRoom;
      } else {
        formattedRoom = 'Room $cleanRoom';
      }
    }

    String formattedBlock = '';
    if (cleanBlock != null && cleanBlock.isNotEmpty) {
      if (RegExp(r'\b(block|building|wing)\b', caseSensitive: false).hasMatch(cleanBlock)) {
        formattedBlock = cleanBlock;
      } else {
        formattedBlock = 'Block $cleanBlock';
      }
    }

    if (formattedBlock.isNotEmpty && formattedRoom.isNotEmpty) {
      locationPart = ' in $formattedBlock, $formattedRoom';
    } else if (formattedBlock.isNotEmpty) {
      locationPart = ' in $formattedBlock';
    } else if (formattedRoom.isNotEmpty) {
      locationPart = ' in $formattedRoom';
    } else {
      locationPart = ' in 5 mins';
    }

    return 'Next Class: $subjectName$locationPart';
  }

  int _stableId(String input) {
    const int fnvPrime = 16777619;
    int hash = 2166136261;

    for (var i = 0; i < input.length; i++) {
      hash ^= input.codeUnitAt(i);
      hash = (hash * fnvPrime) & 0x7fffffff;
    }

    return hash;
  }

  Future<void> _configureLocalTimeZone() async {
    tz.initializeTimeZones();
    final timeZoneInfo = await FlutterTimezone.getLocalTimezone();
    
    // Handle legacy timezone names
    var identifier = timeZoneInfo.identifier;
    if (identifier == 'Asia/Calcutta') {
      identifier = 'Asia/Kolkata';
    }
    
    tz.setLocalLocation(tz.getLocation(identifier));
  }

  Future<void> _requestAndroidPermission() async {
    final androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

    try {
      await androidPlugin?.requestNotificationsPermission();
    } catch (e) {
      debugPrint('NotificationService: Permission request skipped in background isolate ($e)');
    }
    try {
      await androidPlugin?.requestExactAlarmsPermission();
    } catch (e) {
      // Silently fail - exact alarm permission is optional
    }
  }

  Future<AndroidScheduleMode> _androidScheduleMode() async {
    final androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    final canScheduleExact = await androidPlugin?.canScheduleExactNotifications() ?? false;
    if (canScheduleExact) {
      return AndroidScheduleMode.exactAllowWhileIdle;
    }
    return AndroidScheduleMode.inexactAllowWhileIdle;
  }

  Future<void> _handleNotificationResponse(NotificationResponse response) async {
    var payload = response.payload;
    
    // Handle notification tap (no action button pressed)
    if (response.actionId == null || response.actionId!.isEmpty) {
      _navigationController.add(NavigationEvent(route: '/today'));
      return;
    }
    
    // Handle action button taps
    if (response.actionId != 'mark_present' && response.actionId != 'mark_absent') {
      return;
    }

    // Try to get payload from stored map if not in response
    if ((payload == null || payload.isEmpty) && response.id != null) {
      payload = _payloadMap[response.id];
    }

    if (payload == null || payload.isEmpty) {
      return;
    }

    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      final subjectId = data['subjectId'] as String?;
      final dateString = data['date'] as String?;
      final slotKey = data['slotKey'] as String?;

      if (subjectId == null || dateString == null) {
        return;
      }

      final status = response.actionId == 'mark_present'
          ? AttendanceStatus.attended
          : AttendanceStatus.absent;

      final date = DateTime.parse(dateString);

      if (response.id != null) {
        await _plugin.cancel(id: response.id!);
      }
      
      // Show confirmation notification
      final statusText = status == AttendanceStatus.attended ? 'Present' : 'Absent';
      _showConfirmationNotification(response.id ?? 0, subjectId, statusText);
      
      // Emit action to mark attendance
      _actionController.add(
        AttendanceAction(
          subjectId: subjectId,
          date: date,
          status: status,
          slotKey: slotKey,
          notificationId: response.id,
        ),
      );
      
      // Clean up payload from map
      if (response.id != null) {
        _payloadMap.remove(response.id);
      }
    } catch (e) {
      // Clean up even if there was an error
      if (response.id != null) {
        _payloadMap.remove(response.id);
      }
    }
  }

  Future<void> showAttendanceMarkedNotification({
    required int notificationId,
    required String subjectId,
    required AttendanceStatus status,
  }) async {
    final statusText = status == AttendanceStatus.attended ? 'Present' : 'Absent';
    await _showConfirmationNotification(notificationId, subjectId, statusText);
  }

  Future<void> _showConfirmationNotification(int notificationId, String subjectId, String statusText) async {
    final databaseService = DatabaseService();
    final subjects = await databaseService.loadSubjects();
    Subject? subject;
    for (final s in subjects) {
      if (s.id == subjectId) {
        subject = s;
        break;
      }
    }
    final subjectName = subject?.name ?? 'Class';

    final confirmationDetails = NotificationDetails(
      android: AndroidNotificationDetails(
        'attendance_reminders',
        'Attendance reminders',
        channelDescription: 'Reminders to mark attendance after class ends',
        importance: Importance.max,
        priority: Priority.high,
        icon: 'icon_noti',
        enableVibration: true,
        autoCancel: true,
      ),
    );

    try {
      await _plugin.show(
        id: notificationId,
        title: 'Attendance Marked',
        body: '$subjectName marked as $statusText',
        notificationDetails: confirmationDetails,
      );
    } catch (e) {
      // Silently fail - confirmation notification error
    }
  }

  /// Displays a system notification when a backup is generated.
  /// Uses a standalone plugin instance with minimal init so it works
  /// from background WorkManager isolates (no Activity context available).
  Future<void> showBackupNotification({
    required String title,
    required String body,
  }) async {
    try {
      // Create a dedicated plugin instance for background-safe notification.
      // We intentionally skip _requestAndroidPermission() because that
      // requires an Activity context which doesn't exist in WorkManager tasks.
      final bgPlugin = FlutterLocalNotificationsPlugin();
      const androidSettings = AndroidInitializationSettings('icon_noti');
      const initSettings = InitializationSettings(android: androidSettings);
      await bgPlugin.initialize(settings: initSettings);

      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          'semester_backups',
          'Semester Backups',
          channelDescription: 'Notifications for automatic and manual semester backups',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          icon: 'icon_noti',
          autoCancel: true,
        ),
      );

      await bgPlugin.show(
        id: 99999,
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (e) {
      debugPrint('Error showing backup notification: $e');
    }
  }

  /// Displays a notification when a background backup is scheduled (e.g. 5-minute exit backup).
  Future<void> showScheduledBackupNotification({
    required String title,
    required String body,
  }) async {
    try {
      final bgPlugin = FlutterLocalNotificationsPlugin();
      const androidSettings = AndroidInitializationSettings('icon_noti');
      const initSettings = InitializationSettings(android: androidSettings);
      await bgPlugin.initialize(settings: initSettings);

      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          'semester_backups',
          'Semester Backups',
          channelDescription: 'Notifications for automatic and manual semester backups',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          icon: 'icon_noti',
          autoCancel: true,
        ),
      );

      await bgPlugin.show(
        id: 99998,
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (e) {
      debugPrint('Error showing scheduled backup notification: $e');
    }
  }

  /// Dismisses the scheduled countdown notification (id: 99998)
  Future<void> cancelScheduledBackupNotification() async {
    try {
      final bgPlugin = FlutterLocalNotificationsPlugin();
      await bgPlugin.cancel(id: 99998);
    } catch (e) {
      debugPrint('Error canceling scheduled backup notification: $e');
    }
  }

  /// Finds the most recent unmarked class attendance of today, and schedules a notification
  /// to fire exactly 15 seconds from now.
  /// Returns the name/acronym of the subject if scheduled, or null if no unmarked classes exist.
  Future<String?> triggerTestNotificationAfter15Seconds(List<Subject> subjects) async {
    await init();
    final now = tz.TZDateTime.now(tz.local);
    final today = DateTime(now.year, now.month, now.day);
    final existingAttendance = await DatabaseService().loadAttendance();
    final List<Map<String, dynamic>> todayUnmarkedSlots = [];

    for (final subject in subjects) {
      for (final slot in subject.schedule) {
        if (!slot.occursOnDate(today)) {
          continue;
        }

        final isAlreadyMarked = isClassAlreadyMarked(
          existingAttendance: existingAttendance,
          subjectId: subject.id,
          date: today,
          slotKey: slot.slotKey,
        );

        if (!isAlreadyMarked) {
          todayUnmarkedSlots.add({
            'subject': subject,
            'slot': slot,
          });
        }
      }
    }

    if (todayUnmarkedSlots.isEmpty) {
      return null;
    }

    DateTime getSlotEnd(TimeSlot slot) {
      return DateTime(today.year, today.month, today.day, slot.endTime.hour, slot.endTime.minute);
    }

    // Sort unmarked slots by their end time chronologically
    todayUnmarkedSlots.sort((a, b) {
      final slotA = a['slot'] as TimeSlot;
      final slotB = b['slot'] as TimeSlot;
      return getSlotEnd(slotA).compareTo(getSlotEnd(slotB));
    });

    final nowDateTime = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    
    // Find the one that ended most recently before or at "now"
    Map<String, dynamic>? selected;
    for (final item in todayUnmarkedSlots.reversed) {
      final slot = item['slot'] as TimeSlot;
      final end = getSlotEnd(slot);
      if (!end.isAfter(nowDateTime)) {
        selected = item;
        break;
      }
    }

    // If none has ended yet, pick the first one (earliest ending slot of the day)
    selected ??= todayUnmarkedSlots.first;

    final triggerTime = now.add(const Duration(seconds: 15));
    final subject = selected['subject'] as Subject;
    final slot = selected['slot'] as TimeSlot;
    final notificationId = _notificationId(subject.id, slot);
    final displayName = subject.acronym ?? subject.name;

    final payload = jsonEncode({
      'subjectId': subject.id,
      'date': today.toIso8601String(),
      'slotKey': slot.slotKey,
    });

    final scheduleMode = await _androidScheduleMode();

    await _plugin.zonedSchedule(
      id: notificationId,
      title: 'Mark attendance',
      body: 'Class ended: $displayName',
      scheduledDate: triggerTime,
      notificationDetails: _notificationDetails(),
      androidScheduleMode: scheduleMode,
      payload: payload,
    );

    return displayName;
  }

  /// Finds the next upcoming class of today, and schedules a 5-minute pre-class notification
  /// to fire in 15 seconds.
  /// Returns the formatted pre-class notification title if scheduled, or null if no classes exist.
  Future<String?> triggerTestPreClassNotificationAfter15Seconds(List<Subject> subjects) async {
    await init();
    final now = tz.TZDateTime.now(tz.local);
    final today = DateTime(now.year, now.month, now.day);
    final locations = await DatabaseService().loadLocations();
    final locationMap = {for (final l in locations) l.id: l};
    final existingAttendance = await DatabaseService().loadAttendance();
    final List<Map<String, dynamic>> todaySlots = [];

    for (final subject in subjects) {
      for (final slot in subject.schedule) {
        if (!slot.occursOnDate(today)) {
          continue;
        }

        final isAlreadyMarked = isClassAlreadyMarked(
          existingAttendance: existingAttendance,
          subjectId: subject.id,
          date: today,
          slotKey: slot.slotKey,
        );

        if (!isAlreadyMarked) {
          todaySlots.add({
            'subject': subject,
            'slot': slot,
          });
        }
      }
    }

    if (todaySlots.isEmpty) {
      return null;
    }

    DateTime getSlotStart(TimeSlot slot) {
      return DateTime(today.year, today.month, today.day, slot.startTime.hour, slot.startTime.minute);
    }

    todaySlots.sort((a, b) {
      final slotA = a['slot'] as TimeSlot;
      final slotB = b['slot'] as TimeSlot;
      return getSlotStart(slotA).compareTo(getSlotStart(slotB));
    });

    final selected = todaySlots.first;
    final triggerTime = now.add(const Duration(seconds: 15));
    final subject = selected['subject'] as Subject;
    final slot = selected['slot'] as TimeSlot;
    final preClassNotificationId = _preClassNotificationId(subject.id, slot);
    final displayName = subject.acronym ?? subject.name;

    final locId = subject.getEffectiveLocationId(slot);
    final locConfig = locId != null ? locationMap[locId] : null;
    final roomName = subject.getEffectiveRoom(slot) ?? locConfig?.name;
    final blockName = subject.getEffectiveBlock(slot) ?? locConfig?.block;
    final preClassTitle = _formatPreClassTitle(
      subjectName: displayName,
      room: roomName,
      block: blockName,
    );

    final payload = jsonEncode({
      'type': 'pre_class',
      'subjectId': subject.id,
      'date': today.toIso8601String(),
      'slotKey': slot.slotKey,
    });

    final scheduleMode = await _androidScheduleMode();

    await _plugin.zonedSchedule(
      id: preClassNotificationId,
      title: preClassTitle,
      body: null,
      scheduledDate: triggerTime,
      notificationDetails: _preClassNotificationDetails(),
      androidScheduleMode: scheduleMode,
      payload: payload,
    );

    return preClassTitle;
  }
}

@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  
  final payload = response.payload;
  if (payload == null || payload.isEmpty) {
    return;
  }

  if (response.actionId != 'mark_present' && response.actionId != 'mark_absent') {
    return;
  }

  try {
    final data = jsonDecode(payload) as Map<String, dynamic>;
    final subjectId = data['subjectId'] as String?;
    final dateString = data['date'] as String?;
    final slotKey = data['slotKey'] as String?;

    if (subjectId == null || dateString == null) {
      return;
    }

    final status = response.actionId == 'mark_present'
        ? AttendanceStatus.attended
        : AttendanceStatus.absent;

    final date = DateTime.parse(dateString);

    // Save attendance directly using DatabaseService
    final databaseService = DatabaseService();
    await databaseService.init();

    final records = await databaseService.loadAttendance();
    final mutableRecords = List<Attendance>.from(records);

    final normDate = DateTime(date.year, date.month, date.day);

    // Index existing records to find duplicates
    int matchIndex = -1;
    for (int i = 0; i < mutableRecords.length; i++) {
      final r = mutableRecords[i];
      final rNormDate = DateTime(r.date.year, r.date.month, r.date.day);
      if (r.subjectId == subjectId &&
          rNormDate == normDate &&
          (r.slotKey ?? '') == (slotKey ?? '')) {
        matchIndex = i;
        break;
      }
    }

    final newRecord = Attendance(
      subjectId: subjectId,
      date: date,
      status: status,
      slotKey: slotKey,
    );

    if (matchIndex != -1) {
      mutableRecords[matchIndex] = newRecord;
    } else {
      mutableRecords.add(newRecord);
    }

    await databaseService.saveSingleAttendance(newRecord);

    final actionPort = IsolateNameServer.lookupPortByName(NotificationService.actionPortName);
    actionPort?.send({
      'type': 'attendance_marked',
      'subjectId': subjectId,
      'date': date.toIso8601String(),
      'slotKey': slotKey,
      'notificationId': response.id,
      'status': status.index,
    });

    // Dismiss the original notification
    final plugin = FlutterLocalNotificationsPlugin();
    if (response.id != null) {
      await plugin.cancel(id: response.id!);
    }

    // Show a confirmation notification
    final statusText = status == AttendanceStatus.attended ? 'Present' : 'Absent';
    
    final confirmationDetails = NotificationDetails(
      android: AndroidNotificationDetails(
        'attendance_reminders',
        'Attendance reminders',
        channelDescription: 'Reminders to mark attendance after class ends',
        importance: Importance.max,
        priority: Priority.high,
        icon: 'icon_noti',
        enableVibration: true,
        autoCancel: true,
      ),
    );

    if (response.id != null) {
      final subjects = await databaseService.loadSubjects();
      Subject? subject;
      for (final s in subjects) {
        if (s.id == subjectId) {
          subject = s;
          break;
        }
      }
      final subjectName = subject?.name ?? 'Class';

      await plugin.show(
        id: response.id!,
        title: 'Attendance Marked',
        body: '$subjectName marked as $statusText',
        notificationDetails: confirmationDetails,
      );
    }
  } catch (e) {
    debugPrint('Error in notificationTapBackground: $e');
  }
}
