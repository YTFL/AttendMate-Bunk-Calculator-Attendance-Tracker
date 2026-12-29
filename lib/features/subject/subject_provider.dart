import 'dart:async';
import 'package:flutter/material.dart';

import '../attendance/attendance_model.dart';
import '../attendance/attendance_provider.dart';
import '../../services/backup_service.dart';
import '../../services/database_service.dart';
import '../../services/notification_service.dart';
import '../../services/system_calendar_service.dart';
import '../calendar/calendar_utils.dart' hide isSameDay;
import 'subject_model.dart';
import '../../utils/timetable_import_utils.dart';
import '../../utils/string_extension.dart';

class TimetableUpdateResult {
  final int matchedSubjects;
  final int newSubjects;
  final int retiredSubjects;
  final int changedSubjectSchedules;

  const TimetableUpdateResult({
    required this.matchedSubjects,
    required this.newSubjects,
    required this.retiredSubjects,
    required this.changedSubjectSchedules,
  });
}

class ExtraClassMutationResult {
  final bool success;
  final String message;

  const ExtraClassMutationResult({
    required this.success,
    required this.message,
  });
}

class DayTimetableCopyResult {
  final int copiedClasses;
  final int replacedClasses;

  const DayTimetableCopyResult({
    required this.copiedClasses,
    required this.replacedClasses,
  });

  bool get hasSourceClasses => copiedClasses > 0;
  bool get replacedExistingClasses => replacedClasses > 0;
}

class SubjectProvider with ChangeNotifier {
  List<Subject> _subjects = [];
  final DatabaseService _databaseService = DatabaseService();
  final AttendanceProvider _attendanceProvider;
  bool _isLoading = true;

  List<Subject> get subjects => _subjects;
  bool get isLoading => _isLoading;

  SubjectProvider(this._attendanceProvider) {
    _loadSubjects();
    _attendanceProvider.addListener(_onAttendanceChanged);
  }

  @override
  void dispose() {
    _attendanceProvider.removeListener(_onAttendanceChanged);
    _autoSyncTimer?.cancel();
    _notificationSyncTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadSubjects() async {
    try {
      _subjects = await _databaseService.loadSubjects();
      await _refreshAttendanceReminders();
    } catch (e) {
      // Silently fail - will use empty list as default
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }
  
  /// Reload subjects from database (useful after clearing data or resuming from background)
  Future<void> reloadSubjects({bool showLoading = false}) async {
    if (showLoading) {
      _isLoading = true;
      notifyListeners();
    }
    await _loadSubjects();
  }

  Future<void> addSubject(Subject subject) async {
    try {
      _subjects.add(subject);
      await _databaseService.saveSubjects(_subjects);
      await _refreshAttendanceReminders();
      await BackupService().notifyDataChanged();
      notifyListeners();
      _scheduleAutoSync();
    } catch (e) {
      // Rollback
      _subjects.removeWhere((s) => s.id == subject.id);
      rethrow;
    }
  }

  Future<void> bulkImportSubjects(List<Subject> subjects) async {
    _subjects.addAll(subjects);
    await _databaseService.saveSubjects(_subjects);
    await _refreshAttendanceReminders();
    await BackupService().notifyDataChanged();
    notifyListeners();
    _scheduleAutoSync();
  }

  Future<int> importNewSubjectsMidSemester({
    required List<Subject> newSubjects,
    required DateTime effectiveFromDate,
  }) async {
    final normalizedDate = normalizeDate(effectiveFromDate) ?? effectiveFromDate;
    final seeded = <Subject>[];

    for (final s in newSubjects) {
      final seededSchedule = s.schedule.map((slot) {
        if (slot.isSpecialClass) return slot;
        return slot.copyWith(
          effectiveFrom: normalizedDate,
          clearEffectiveUntil: true,
        );
      }).toList();
      seeded.add(s.copyWith(schedule: seededSchedule));
    }

    _subjects.addAll(seeded);
    await _databaseService.saveSubjects(_subjects);
    await _refreshAttendanceReminders();
    await BackupService().notifyDataChanged();
    notifyListeners();
    _scheduleAutoSync();
    return seeded.length;
  }

  Future<int> importSpecialOneOffClasses(List<SpecialClassImportItem> items) async {
    if (items.isEmpty) return 0;
    final updated = List<Subject>.from(_subjects);
    int addedCount = 0;

    for (final item in items) {
      final targetName = (item.subjectName ?? '').trim().toLowerCase();
      final targetAcronym = (item.subjectAcronym ?? '').trim().toLowerCase();

      int existingIdx = -1;
      if (targetAcronym.isNotEmpty) {
        existingIdx = updated.indexWhere(
          (s) => (s.acronym ?? '').trim().toLowerCase() == targetAcronym,
        );
      }
      if (existingIdx == -1 && targetName.isNotEmpty) {
        existingIdx = updated.indexWhere(
          (s) => s.name.trim().toLowerCase() == targetName,
        );
      }

      if (existingIdx != -1) {
        final existing = updated[existingIdx];
        final updatedSchedule = schedulePreservingExtraClasses(
          replacement: [item.slot],
          existing: existing.schedule,
        );
        updated[existingIdx] = existing.copyWith(
          schedule: _sortedSchedule(updatedSchedule),
        );
        addedCount++;
      } else {
        final name = item.subjectName ?? item.subjectAcronym ?? 'Special Class';
        final acronym = item.subjectAcronym ?? name.acronymFromName();
        final usedColors = updated.map((s) => s.color).toSet();
        final newSub = Subject(
          name: name,
          acronym: acronym,
          color: TimetableImportUtils.getRandomUnusedColor(usedColors),
          schedule: [item.slot],
          targetAttendance: 75,
        );
        updated.add(newSub);
        addedCount++;
      }
    }

    _subjects = updated;
    await _databaseService.saveSubjects(_subjects);
    await _refreshAttendanceReminders();
    await BackupService().notifyDataChanged();
    notifyListeners();
    _scheduleAutoSync();
    return addedCount;
  }

  Future<TimetableUpdateResult> applyTimetableUpdateFromDate(
    List<Subject> importedSubjects,
    DateTime effectiveFromDate,
  ) async {
    final normalizedEffectiveFrom = normalizeDate(effectiveFromDate) ?? effectiveFromDate;
    final imported = List<Subject>.from(importedSubjects);
    final updatedSubjects = List<Subject>.from(_subjects);
    final matchedExistingIds = <String>{};
    final affectedSubjectIds = <String>{};


    int matchedCount = 0;
    int changedCount = 0;

    for (final importedSubject in imported) {
      final matchIndex = _findMatchingSubjectIndex(
        existingSubjects: updatedSubjects,
        importedSubject: importedSubject,
        matchedExistingIds: matchedExistingIds,
      );

      if (matchIndex == -1) {
        final seededSchedule = importedSubject.schedule.map((slot) {
          if (slot.isSpecialClass) {
            return slot;
          }
          return slot.copyWith(
            effectiveFrom: normalizedEffectiveFrom,
            clearEffectiveUntil: true,
          );
        }).toList();

        updatedSubjects.add(importedSubject.copyWith(schedule: seededSchedule));
        continue;
      }

      matchedCount++;
      final existing = updatedSubjects[matchIndex];
      matchedExistingIds.add(existing.id);
      affectedSubjectIds.add(existing.id);

      final importedNewSlots = importedSubject.schedule.map((slot) {
        TimeSlot? matchingExistingSlot;
        for (final s in existing.schedule) {
          if (s.day == slot.day &&
              s.startTime.hour == slot.startTime.hour &&
              s.startTime.minute == slot.startTime.minute) {
            matchingExistingSlot = s;
            break;
          }
        }

        final slotRoom = slot.room ?? matchingExistingSlot?.room;
        final slotBlock = slot.block ?? matchingExistingSlot?.block;
        final slotLocationId = slot.locationId ?? matchingExistingSlot?.locationId;

        if (slot.isSpecialClass) {
          return slot.copyWith(
            room: slotRoom,
            block: slotBlock,
            locationId: slotLocationId,
          );
        }

        return slot.copyWith(
          effectiveFrom: normalizedEffectiveFrom,
          clearEffectiveUntil: true,
          room: slotRoom,
          block: slotBlock,
          locationId: slotLocationId,
        );
      }).toList();

      final oldWeeklyBeforeCutoff = _closeWeeklySlotsFromDate(
        existing.schedule,
        normalizedEffectiveFrom,
      );

      final mergedSchedule = schedulePreservingExtraClasses(
        replacement: <TimeSlot>[
          ...oldWeeklyBeforeCutoff,
          ...importedNewSlots,
        ],
        existing: existing.schedule,
      );

      final updatedSubject = existing.copyWith(
        name: importedSubject.name,
        acronym: importedSubject.acronym,
        color: importedSubject.color,
        targetAttendance: importedSubject.targetAttendance,
        room: () => importedSubject.room ?? existing.room,
        block: () => importedSubject.block ?? existing.block,
        locationId: () => importedSubject.locationId ?? existing.locationId,
        schedule: _sortedSchedule(mergedSchedule),
      );


      if (_scheduleFingerprint(existing.schedule) !=
          _scheduleFingerprint(updatedSubject.schedule)) {
        changedCount++;
      }

      updatedSubjects[matchIndex] = updatedSubject;
    }

    _subjects = updatedSubjects;
    await _databaseService.saveSubjects(_subjects);

    for (final subjectId in affectedSubjectIds) {
      await _attendanceProvider.deleteRecordsForSubjectFromDate(
        subjectId,
        normalizedEffectiveFrom,
      );
    }

    await _refreshAttendanceReminders();
    notifyListeners();
    _scheduleAutoSync();

    return TimetableUpdateResult(
      matchedSubjects: matchedCount,
      newSubjects: imported.length - matchedCount,
      retiredSubjects: 0,
      changedSubjectSchedules: changedCount,
    );
  }


  int _findMatchingSubjectIndex({
    required List<Subject> existingSubjects,
    required Subject importedSubject,
    required Set<String> matchedExistingIds,
  }) {
    final importedAcronym = _normalizeToken(importedSubject.acronym);
    if (importedAcronym.isNotEmpty) {
      final byAcronym = existingSubjects.indexWhere(
        (existing) =>
            !matchedExistingIds.contains(existing.id) &&
            _normalizeToken(existing.acronym) == importedAcronym,
      );
      if (byAcronym != -1) {
        return byAcronym;
      }
    }

    final importedName = _normalizeToken(importedSubject.name);
    return existingSubjects.indexWhere(
      (existing) =>
          !matchedExistingIds.contains(existing.id) &&
          _normalizeToken(existing.name) == importedName,
    );
  }

  List<TimeSlot> _closeWeeklySlotsFromDate(
    List<TimeSlot> schedule,
    DateTime effectiveFrom,
  ) {
    final cutoffEnd = effectiveFrom.subtract(const Duration(days: 1));
    final normalizedCutoffEnd = normalizeDate(cutoffEnd) ?? cutoffEnd;

    return schedule.where((slot) {
      if (slot.isSpecialClass) {
        final specDate = normalizeDate(slot.specificDate);
        if (specDate != null && !specDate.isBefore(effectiveFrom)) {
          return false;
        }
        return true;
      }
      final from = normalizeDate(slot.effectiveFrom);
      if (from != null && !from.isBefore(effectiveFrom)) {
        return false;
      }
      return true;
    }).map((slot) {
      if (slot.isSpecialClass) {
        return slot;
      }

      final until = normalizeDate(slot.effectiveUntil);
      if (until != null && until.isBefore(effectiveFrom)) {
        return slot;
      }

      return slot.copyWith(effectiveUntil: normalizedCutoffEnd);
    }).toList();
  }


  String _normalizeToken(String? value) {
    return (value ?? '').trim().toLowerCase();
  }

  List<TimeSlot> _sortedSchedule(List<TimeSlot> schedule) {
    final sorted = List<TimeSlot>.from(schedule);
    sorted.sort((a, b) {
      final aSpecific = normalizeDate(a.specificDate);
      final bSpecific = normalizeDate(b.specificDate);
      if (aSpecific != null && bSpecific != null) {
        final compareSpecific = aSpecific.compareTo(bSpecific);
        if (compareSpecific != 0) {
          return compareSpecific;
        }
      }

      if (aSpecific == null && bSpecific != null) {
        return -1;
      }
      if (aSpecific != null && bSpecific == null) {
        return 1;
      }

      final compareDay = a.day.index.compareTo(b.day.index);
      if (compareDay != 0) {
        return compareDay;
      }

      final aStart = a.startTime.hour * 60 + a.startTime.minute;
      final bStart = b.startTime.hour * 60 + b.startTime.minute;
      if (aStart != bStart) {
        return aStart.compareTo(bStart);
      }

      final aFrom = normalizeDate(a.effectiveFrom);
      final bFrom = normalizeDate(b.effectiveFrom);
      if (aFrom == null && bFrom != null) {
        return -1;
      }
      if (aFrom != null && bFrom == null) {
        return 1;
      }
      if (aFrom != null && bFrom != null) {
        final compareFrom = aFrom.compareTo(bFrom);
        if (compareFrom != 0) {
          return compareFrom;
        }
      }

      final aEnd = a.endTime.hour * 60 + a.endTime.minute;
      final bEnd = b.endTime.hour * 60 + b.endTime.minute;
      return aEnd.compareTo(bEnd);
    });
    return sorted;
  }

  String _scheduleFingerprint(List<TimeSlot> schedule) {
    final sorted = _sortedSchedule(schedule);
    return sorted
        .map(
          (slot) => [
            slot.day.index,
            slot.startTime.hour,
            slot.startTime.minute,
            slot.endTime.hour,
            slot.endTime.minute,
            normalizeDate(slot.specificDate)?.toIso8601String() ?? '',
            normalizeDate(slot.effectiveFrom)?.toIso8601String() ?? '',
            normalizeDate(slot.effectiveUntil)?.toIso8601String() ?? '',
            slot.isExtra ? 'extra' : '',
          ].join('|'),
        )
        .join('~');
  }

  Future<void> updateSubject(Subject oldSubject, Subject newSubject) async {
    final index = _subjects.indexWhere((s) => s.id == oldSubject.id);
    if (index != -1) {
      _subjects[index] = newSubject;
      await _databaseService.saveSubjects(_subjects);
      await _refreshAttendanceReminders();
      await BackupService().notifyDataChanged();
      notifyListeners();
      _scheduleAutoSync();
    }
  }

  Future<void> updateManualAttendanceCounts({
    required String subjectId,
    required int classesHeld,
    required int classesAttended,
    required DateTime effectiveFrom,
  }) async {
    final index = _subjects.indexWhere((subject) => subject.id == subjectId);
    if (index == -1) {
      return;
    }

    final updated = _subjects[index].copyWithManualAttendanceOverride(
      effectiveFrom: effectiveFrom,
      classesHeld: classesHeld,
      classesAttended: classesAttended,
    );

    _subjects[index] = updated;
    await _databaseService.saveSubjects(_subjects);
    notifyListeners();
  }

  Future<void> resetManualBaseline(String subjectId) async {
    final index = _subjects.indexWhere((subject) => subject.id == subjectId);
    if (index == -1) {
      return;
    }

    final updated = _subjects[index].copyWithClearedManualAttendanceOverride();
    _subjects[index] = updated;
    await _databaseService.saveSubjects(_subjects);
    notifyListeners();
  }

  Future<DayTimetableCopyResult> copyDayTimetable({
    required DateTime sourceDate,
    required DateTime targetDate,
  }) async {
    final normalizedSource = normalizeDate(sourceDate) ?? sourceDate;
    final normalizedTarget = normalizeDate(targetDate) ?? targetDate;

    if (isSameDay(normalizedSource, normalizedTarget)) {
      return const DayTimetableCopyResult(copiedClasses: 0, replacedClasses: 0);
    }

    int sourceClassCount = 0;
    int replacedClassCount = 0;
    final dayBeforeTarget =
        normalizeDate(normalizedTarget.subtract(const Duration(days: 1))) ??
            normalizedTarget.subtract(const Duration(days: 1));
    final dayAfterTarget =
        normalizeDate(normalizedTarget.add(const Duration(days: 1))) ??
            normalizedTarget.add(const Duration(days: 1));
    final targetWeekday = DayOfWeek.values[normalizedTarget.weekday - 1];

    final updatedSubjects = <Subject>[];

    for (final subject in _subjects) {
      final copiedSlotsForSubject = subject.schedule
          .where((slot) => slot.occursOnDate(normalizedSource))
          .toList();
      sourceClassCount += copiedSlotsForSubject.length;

      final nextSchedule = <TimeSlot>[];

      for (final slot in subject.schedule) {
        final slotSpecificDate = normalizeDate(slot.specificDate);
        if (slotSpecificDate != null && isSameDay(slotSpecificDate, normalizedTarget)) {
          replacedClassCount++;
          // Immediately delete replaced one-off calendar event if tracked
          _databaseService.getSystemCalendarEvent(
            subjectId: subject.id,
            slotKey: slot.slotKey,
          ).then((evId) {
            if (evId != null) {
              SystemCalendarService.deleteEventDirectly(evId);
              _databaseService.deleteSystemCalendarEvent(evId);
            }
          });
          continue;
        }

        if (!slot.isSpecialClass && slot.occursOnDate(normalizedTarget)) {
          replacedClassCount++;
          final from = normalizeDate(slot.effectiveFrom);
          final until = normalizeDate(slot.effectiveUntil);

          final canKeepBefore = from == null || !from.isAfter(dayBeforeTarget);
          if (canKeepBefore) {
            final beforeUntil =
                (until == null || until.isAfter(dayBeforeTarget)) ? dayBeforeTarget : until;
            if (from == null || !from.isAfter(beforeUntil)) {
              nextSchedule.add(slot.copyWith(effectiveUntil: beforeUntil));
            }
          }

          final canKeepAfter = until == null || !until.isBefore(dayAfterTarget);
          if (canKeepAfter) {
            final afterFrom = (from == null || from.isBefore(dayAfterTarget))
                ? dayAfterTarget
                : from;
            if (until == null || !afterFrom.isAfter(until)) {
              nextSchedule.add(slot.copyWith(effectiveFrom: afterFrom));
            }
          }

          continue;
        }

        nextSchedule.add(slot);
      }

      for (final slot in copiedSlotsForSubject) {
        nextSchedule.add(
          TimeSlot(
            day: targetWeekday,
            startTime: slot.startTime,
            endTime: slot.endTime,
            specificDate: normalizedTarget,
            isExtra: true,
          ),
        );
      }

      updatedSubjects.add(subject.copyWith(schedule: _sortedSchedule(nextSchedule)));
    }

    if (sourceClassCount == 0) {
      return const DayTimetableCopyResult(copiedClasses: 0, replacedClasses: 0);
    }

    _subjects = updatedSubjects;
    await _databaseService.saveSubjects(_subjects);
    await _attendanceProvider.deleteRecordsForDate(normalizedTarget);
    await _refreshAttendanceReminders();
    notifyListeners();
    _scheduleAutoSync();

    return DayTimetableCopyResult(
      copiedClasses: sourceClassCount,
      replacedClasses: replacedClassCount,
    );
  }

  Future<ExtraClassMutationResult> addExtraClass({
    required String subjectId,
    required DateTime date,
    required TimeOfDay startTime,
    required TimeOfDay endTime,
  }) async {
    final index = _subjects.indexWhere((subject) => subject.id == subjectId);
    if (index == -1) {
      return const ExtraClassMutationResult(
        success: false,
        message: 'Subject not found.',
      );
    }

    final subject = _subjects[index];
    final normalizedDate = normalizeDate(date) ?? date;
    final startMinutes = startTime.hour * 60 + startTime.minute;
    final endMinutes = endTime.hour * 60 + endTime.minute;
    if (endMinutes <= startMinutes) {
      return const ExtraClassMutationResult(
        success: false,
        message: 'End time must be after the start time.',
      );
    }

    if (CalendarUtils.isLockedByManualOverride(subject, normalizedDate)) {
      return const ExtraClassMutationResult(
        success: false,
        message: 'This date is locked by a manual attendance baseline.',
      );
    }

    for (final other in _subjects) {
      for (final slot in other.schedule) {
        if (!slot.occursOnDate(normalizedDate)) {
          continue;
        }
        if (slot.overlapsMinutes(startMinutes, endMinutes)) {
          return ExtraClassMutationResult(
            success: false,
            message: 'That time overlaps an existing ${other.name} class.',
          );
        }
      }
    }

    final extraSlot = TimeSlot(
      day: DayOfWeek.values[normalizedDate.weekday - 1],
      startTime: startTime,
      endTime: endTime,
      specificDate: normalizedDate,
      isExtra: true,
    );

    _subjects[index] = subject.copyWith(
      schedule: _sortedSchedule([...subject.schedule, extraSlot]),
    );
    await _databaseService.saveSubjects(_subjects);
    final plannedLeaves = await _databaseService.loadPlannedLeaves();
    if (plannedLeaves.isNotEmpty) {
      await _attendanceProvider.syncPlannedLeavesWithAttendance(
        plannedLeaves: plannedLeaves,
        subjects: _subjects,
      );
    }
    await _refreshAttendanceReminders();
    await BackupService().notifyDataChanged();
    notifyListeners();
    _scheduleAutoSync();

    return ExtraClassMutationResult(
      success: true,
      message: 'Extra ${subject.name} class added.',
    );
  }

  Future<ExtraClassMutationResult> removeExtraClass({
    required String subjectId,
    required DateTime date,
    required String slotKey,
  }) async {
    final index = _subjects.indexWhere((subject) => subject.id == subjectId);
    if (index == -1) {
      return const ExtraClassMutationResult(
        success: false,
        message: 'Subject not found.',
      );
    }

    final subject = _subjects[index];
    final normalizedDate = normalizeDate(date) ?? date;
    if (CalendarUtils.isLockedByManualOverride(subject, normalizedDate)) {
      return const ExtraClassMutationResult(
        success: false,
        message: 'This date is locked by a manual attendance baseline.',
      );
    }

    final extraExists = subject.schedule.any(
      (slot) => (slot.isExtra || slot.specificDate != null) && slot.slotKey == slotKey,
    );
    if (!extraExists) {
      return const ExtraClassMutationResult(
        success: false,
        message: 'That extra class is no longer on this day.',
      );
    }

    // Immediately remove from system calendar and database
    try {
      final existingSystemEventId = await _databaseService.getSystemCalendarEvent(
        subjectId: subjectId,
        slotKey: slotKey,
      );
      if (existingSystemEventId != null) {
        await SystemCalendarService.deleteEventDirectly(existingSystemEventId);
        await _databaseService.deleteSystemCalendarEvent(existingSystemEventId);
      }
    } catch (e) {
      debugPrint('Error deleting system calendar event for extra class: $e');
    }

    _subjects[index] = subject.copyWith(
      schedule: subject.schedule
          .where((slot) => !((slot.isExtra || slot.specificDate != null) && slot.slotKey == slotKey))
          .toList(),
    );
    await _databaseService.saveSubjects(_subjects);
    await _attendanceProvider.deleteRecordForSubjectOnDate(
      subjectId,
      normalizedDate,
      slotKey: slotKey,
    );
    await _refreshAttendanceReminders();
    await BackupService().notifyDataChanged();
    notifyListeners();
    _scheduleAutoSync();

    return ExtraClassMutationResult(
      success: true,
      message: 'Removed the extra ${subject.name} class.',
    );
  }

  Future<void> deleteSubject(Subject subject) async {
    _subjects.removeWhere((s) => s.id == subject.id);
    await _databaseService.saveSubjects(_subjects);
    await NotificationService().cancelAllRemindersForSubject(subject);
    await _refreshAttendanceReminders();
    await _attendanceProvider.deleteRecordsForSubject(subject.id);

    try {
      final events = await _databaseService.getSystemCalendarEventsForSubject(subject.id);
      for (final ev in events) {
        final evId = ev['eventId'] as String?;
        if (evId != null && evId.isNotEmpty) {
          await SystemCalendarService.deleteEventDirectly(evId);
        }
      }
      await _databaseService.deleteSystemCalendarEventsForSubject(subject.id);
    } catch (e) {
      debugPrint('Error deleting subject calendar events: $e');
    }

    await BackupService().notifyDataChanged();
    notifyListeners();
    _scheduleAutoSync();
  }

  Future<void> _refreshAttendanceReminders() async {
    try {
      await NotificationService().scheduleForSubjects(_subjects);
    } catch (e) {
      // Silently fail - notifications are non-critical
    }
  }

  double getAttendancePercentage(Subject subject) {
    final relevantRecords = _attendanceProvider.attendanceRecords
        .where((r) => r.subjectId == subject.id && r.status != AttendanceStatus.cancelled)
        .toList();

    if (relevantRecords.isEmpty) {
      return 100.0;
    }

    final attendedCount = relevantRecords
        .where((r) => r.status == AttendanceStatus.attended)
        .length;

    return (attendedCount / relevantRecords.length) * 100;
  }

  List<Subject> getClassesForDate(DateTime date) {
    final todaysSubjects = <Subject>[];

    for (var subject in _subjects) {
      final todaysSchedule = subject.schedule.where((s) => s.occursOnDate(date)).toList();
      if (todaysSchedule.isNotEmpty) {
        todaysSubjects.add(subject.copyWith(schedule: todaysSchedule));
      }
    }
    return todaysSubjects;
  }

  /// Get classes for a date, including those marked as holidays
  List<Subject> getClassesForDateIgnoreHoliday(DateTime date) {
    final todaysSubjects = <Subject>[];

    for (var subject in _subjects) {
      final todaysSchedule = subject.schedule.where((s) => s.occursOnDate(date)).toList();
      if (todaysSchedule.isNotEmpty) {
        todaysSubjects.add(subject.copyWith(schedule: todaysSchedule));
      }
    }
    return todaysSubjects;
  }

  Attendance? getAttendanceForSubjectOnDate(
    String subjectId,
    DateTime date, {
    String? slotKey,
  }) {
    return _attendanceProvider.getAttendanceForSubjectOnDate(
      subjectId,
      date,
      slotKey: slotKey,
    );
  }

  Future<void> markAttendance(
    String subjectId,
    DateTime date,
    AttendanceStatus status, {
    String? slotKey,
  }) async {
    final subjectIndex = subjects.indexWhere((s) => s.id == subjectId);
    if (subjectIndex != -1) {
      if (CalendarUtils.isLockedByManualOverride(subjects[subjectIndex], date)) {
        return;
      }
    }

    await _attendanceProvider.markAttendance(
      subjectId,
      date,
      status,
      slotKey: slotKey,
    );
  }

  Future<void> markDayAsHoliday(DateTime date) async {
    final classesForDay = getClassesForDate(date);
    final records = <Attendance>[];
    for (var subject in classesForDay) {
      if (CalendarUtils.isLockedByManualOverride(subject, date)) {
        continue;
      }
      for (final slot in subject.schedule) {
        records.add(Attendance(
          subjectId: subject.id,
          date: date,
          status: AttendanceStatus.cancelled,
          slotKey: slot.slotKey,
        ));
      }
    }
    if (records.isNotEmpty) {
      await _attendanceProvider.markMultipleAttendance(records);
    }
  }

  Future<void> markDayAsAbsent(DateTime date) async {
    final classesForDay = getClassesForDate(date);
    final records = <Attendance>[];
    for (var subject in classesForDay) {
      if (CalendarUtils.isLockedByManualOverride(subject, date)) {
        continue;
      }
      for (final slot in subject.schedule) {
        records.add(Attendance(
          subjectId: subject.id,
          date: date,
          status: AttendanceStatus.absent,
          slotKey: slot.slotKey,
        ));
      }
    }
    if (records.isNotEmpty) {
      await _attendanceProvider.markMultipleAttendance(records);
    }
  }

  /// Check if a date is marked as a holiday
  bool isHoliday(DateTime date) {
    return _attendanceProvider.isHoliday(date);
  }

  /// Check if there are any classes scheduled for a given date (day of week)
  bool hasClassesOnDate(DateTime date) {
    return subjects.any((subject) => subject.schedule.any((s) => s.occursOnDate(date)));
  }

  /// Get all cancelled (holiday) attendance records for a specific date
  List<String> getHolidaySubjectIds(DateTime date) {
    return _attendanceProvider.attendanceRecords
        .where((record) => record.date == date && record.status == AttendanceStatus.cancelled)
        .map((record) => record.subjectId)
        .toList();
  }

  /// Delete attendance record for a specific subject on a specific date
  Future<void> unmarkAttendance(String subjectId, DateTime date, {String? slotKey}) async {
    final subjectIndex = subjects.indexWhere((s) => s.id == subjectId);
    if (subjectIndex != -1) {
      if (CalendarUtils.isLockedByManualOverride(subjects[subjectIndex], date)) {
        return;
      }
    }

    await _attendanceProvider.deleteRecordForSubjectOnDate(
      subjectId,
      date,
      slotKey: slotKey,
    );
  }

  Future<void> unmarkDayAsHoliday(DateTime date) async {
    // Delete all records for this date to completely unmark the holiday
    // This allows the user to mark individual classes as attended/absent later
    await _attendanceProvider.deleteRecordsForDate(date);
  }

  Future<void> markDayAsPresent(DateTime date) async {
    final classesForDay = getClassesForDate(date);
    final records = <Attendance>[];
    for (var subject in classesForDay) {
      if (CalendarUtils.isLockedByManualOverride(subject, date)) {
        continue;
      }
      final slotsForDay = subject.schedule.where((s) => s.occursOnDate(date));
      for (final slot in slotsForDay) {
        records.add(Attendance(
          subjectId: subject.id,
          date: date,
          status: AttendanceStatus.attended,
          slotKey: slot.slotKey,
        ));
      }
    }
    if (records.isNotEmpty) {
      await _attendanceProvider.markMultipleAttendance(records);
    }
  }

  /// Auto-mark all unmarked classes as present at end of day
  /// Only marks classes that don't have any attendance record
  /// Skips if the day is marked as a holiday
  Future<void> autoMarkUnmarkedClassesAsPresent(DateTime date) async {
    // Skip if day is marked as holiday
    if (_attendanceProvider.isHoliday(date)) {
      return;
    }

    final classesForDay = getClassesForDate(date);
    final records = <Attendance>[];
    for (var subject in classesForDay) {
      if (CalendarUtils.isLockedByManualOverride(subject, date)) {
        continue;
      }
      final slotsForDay = subject.schedule.where((s) => s.occursOnDate(date)).toList();
      if (slotsForDay.isEmpty) {
        continue;
      }

      for (final slot in slotsForDay) {
        final attendance = _attendanceProvider.getAttendanceForSubjectOnDate(
          subject.id,
          date,
          slotKey: slot.slotKey,
        );

        if (attendance == null) {
          records.add(Attendance(
            subjectId: subject.id,
            date: date,
            status: AttendanceStatus.attended,
            slotKey: slot.slotKey,
          ));
        }
      }
    }
    if (records.isNotEmpty) {
      await _attendanceProvider.markMultipleAttendance(records);
    }
  }

  Timer? _autoSyncTimer;
  Timer? _notificationSyncTimer;
  bool _isAutoSyncRunning = false;
  bool _autoSyncPending = false;

  /// Returns subjects hydrated with active attendance records from [AttendanceProvider].
  /// Must be used by both automatic and manual calendar sync so Holiday / Absent
  /// exclusions are always reflected.
  List<Subject> getSubjectsWithAttendance() {
    return _subjects.map((subject) {
      final normalRecords = _attendanceProvider.attendanceRecords
          .where((r) => r.subjectId == subject.id)
          .toList();
      final combined = [...subject.attendanceRecords, ...normalRecords];
      return subject.copyWith(attendanceRecords: combined);
    }).toList();
  }

  void _onAttendanceChanged() {
    notifyListeners();
    scheduleAutoSync();
    _scheduleNotificationRefresh();
  }

  void _scheduleNotificationRefresh() {
    if (_isLoading) return;
    _notificationSyncTimer?.cancel();
    _notificationSyncTimer = Timer(const Duration(milliseconds: 1000), () {
      _refreshAttendanceReminders();
    });
  }

  void _scheduleAutoSync() => scheduleAutoSync();

  void scheduleAutoSync() {
    if (_isLoading) return;
    _autoSyncTimer?.cancel();
    // 8-second debounce window allows students to mark attendance across all classes
    // without triggering multiple rapid sync cycles or exhausting cloud API quotas.
    _autoSyncTimer = Timer(const Duration(milliseconds: 8000), () {
      _runAutoSync();
    });
  }

  Future<void> _runAutoSync() async {
    if (_isAutoSyncRunning) {
      _autoSyncPending = true;
      debugPrint("Auto-sync already running; queued follow-up sync.");
      return;
    }
    _isAutoSyncRunning = true;

    try {
      final semester = await _databaseService.loadSemester();
      if (semester == null) {
        return;
      }

      final syncedSubjects = getSubjectsWithAttendance();

      // System Calendar Auto-Sync
      try {
        if (await SystemCalendarService.isSystemSyncEnabled()) {
          await SystemCalendarService.syncFullTimetable(
            subjects: syncedSubjects,
            semester: semester,
            isHoliday: isHoliday,
          );
        }
      } catch (e) {
        debugPrint("System Calendar auto-sync error: $e");
      }
    } catch (e) {
      debugPrint("Auto-sync background error: $e");
    } finally {
      _isAutoSyncRunning = false;
      if (_autoSyncPending) {
        _autoSyncPending = false;
        scheduleAutoSync();
      }
    }
  }
}
