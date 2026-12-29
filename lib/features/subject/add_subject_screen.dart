import 'dart:math';

import 'package:intl/intl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../utils/snackbar_utils.dart';
import '../../utils/string_extension.dart';
import '../../widgets/app_time_picker.dart';
import '../settings/time_format_provider.dart';
import 'class_color_palettes.dart';
import 'elective_option_draft.dart';
import 'subject_model.dart';
import 'subject_provider.dart';
import '../../services/database_service.dart';
import '../location/location_model.dart';
import '../location/location_manager_screen.dart';
import '../semester/semester_provider.dart';
import '../tutorial/tutorial_controller.dart';
import '../tutorial/tutorial_overlay.dart';

class AddSubjectScreen extends StatefulWidget {
  const AddSubjectScreen({super.key});

  @override
  State<AddSubjectScreen> createState() => _AddSubjectScreenState();
}

class _AddSubjectScreenState extends State<AddSubjectScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _acronymController = TextEditingController();

  final GlobalKey _subjectNameKey = GlobalKey();
  final GlobalKey _locationDropdownKey = GlobalKey();
  final GlobalKey _specialToggleKey = GlobalKey();
  final GlobalKey _addSlotKey = GlobalKey();
  final GlobalKey _saveSubjectKey = GlobalKey();

  Color _selectedColor = weeklyClassColors.first;
  bool _isSpecialClass = false;
  bool _isElective = false;
  final _electiveGroupController = TextEditingController(text: 'Elective 1');
  final List<ElectiveOptionDraft> _electiveOptions = [];
  int _selectedElectiveOptionIndex = 0;
  final Set<DateTime> _specialClassDates = <DateTime>{};
  int _targetAttendance = 75;
  final List<TimeSlot> _schedule = [];
  List<LocationConfig> _locations = [];
  LocationConfig? _selectedLocation;
  bool _loadingLocations = true;

  @override
  void initState() {
    super.initState();
    _selectedColor = _pickRandomAvailableColor();
    _loadLocations();

    final semesterProvider = Provider.of<SemesterProvider>(context, listen: false);
    if (semesterProvider.semester != null) {
      _targetAttendance = semesterProvider.semester!.targetPercentage.round();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final tutorialController = Provider.of<TutorialController>(context, listen: false);
        tutorialController.addListener(_onTutorialStepChanged);
      }
    });
  }

  void _onTutorialStepChanged() {
    if (!mounted) return;
    final tutorialController = Provider.of<TutorialController>(context, listen: false);
    if (tutorialController.isActive && (tutorialController.currentStepIndex < 5 || tutorialController.currentStepIndex >= 10)) {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _loadLocations() async {
    final locs = await DatabaseService().loadLocations();
    if (mounted) {
      setState(() {
        _locations = locs;
        _loadingLocations = false;
      });
    }
  }

  @override
  void dispose() {
    try {
      final tutorialController = Provider.of<TutorialController>(context, listen: false);
      tutorialController.removeListener(_onTutorialStepChanged);
    } catch (_) {}
    for (final opt in _electiveOptions) {
      opt.dispose();
    }
    _nameController.dispose();
    _acronymController.dispose();
    _electiveGroupController.dispose();
    super.dispose();
  }

  // ── Color helpers ────────────────────────────────────────────────────────

  Set<int> _getUsedWeeklyColorValues() {
    final subjectProvider =
        Provider.of<SubjectProvider>(context, listen: false);
    return subjectProvider.subjects
        .where((s) => !s.isSpecialClass)
        .map((s) => s.color.toARGB32())
        .toSet();
  }

  Set<int> _getUsedSpecialColorValuesForDate(DateTime date) {
    final normalizedDate = DateTime(date.year, date.month, date.day);
    final subjectProvider =
        Provider.of<SubjectProvider>(context, listen: false);
    return subjectProvider.subjects
        .where((s) => s.isSpecialClass)
        .where((s) =>
            s.specialClassDates.any((d) => isSameDay(d, normalizedDate)) ||
            (s.specialClassDate != null && isSameDay(s.specialClassDate!, normalizedDate)))
        .map((s) => s.color.toARGB32())
        .toSet();
  }

  Set<int> _getUsedColorValuesForCurrentMode() {
    if (_isSpecialClass) {
      if (_specialClassDates.isEmpty) return <int>{};
      final used = <int>{};
      for (final d in _specialClassDates) {
        used.addAll(_getUsedSpecialColorValuesForDate(d));
      }
      return used;
    }
    return _getUsedWeeklyColorValues();
  }

  List<Color> get _activePalette =>
      _isSpecialClass ? specialClassColors : weeklyClassColors;

  Color _pickRandomAvailableColor() {
    final usedColorValues = _getUsedColorValuesForCurrentMode();
    final availableColors = _activePalette
        .where((c) => !usedColorValues.contains(c.toARGB32()))
        .toList();
    final source = availableColors.isEmpty ? _activePalette : availableColors;
    return source[Random().nextInt(source.length)];
  }

  // ── Schedule helpers ─────────────────────────────────────────────────────

  void _sortSchedule() {
    _schedule.sort((a, b) {
      final aDate = a.specificDate;
      final bDate = b.specificDate;
      if (aDate != null && bDate != null) {
        final d = aDate.compareTo(bDate);
        if (d != 0) return d;
      }
      final dayCompare = a.day.index.compareTo(b.day.index);
      if (dayCompare != 0) return dayCompare;
      final aTime = a.startTime.hour * 60 + a.startTime.minute;
      final bTime = b.startTime.hour * 60 + b.startTime.minute;
      return aTime.compareTo(bTime);
    });
  }

  int _toMinutes(TimeOfDay t) => t.hour * 60 + t.minute;

  TimeOfDay _defaultEndTime(TimeOfDay start) {
    final totalMinutes = _toMinutes(start) + 60;
    final candidate = TimeOfDay(
      hour: (totalMinutes ~/ 60) % 24,
      minute: totalMinutes % 60,
    );
    if (_toMinutes(candidate) > _toMinutes(start)) return candidate;
    return const TimeOfDay(hour: 23, minute: 59);
  }



  Future<TimeOfDay?> _selectTime({
    required BuildContext context,
    required TimeOfDay initialTime,
    required String helpText,
  }) async {
    return await showAppTimePicker(
      context: context,
      initialTime: initialTime,
      helpText: helpText,
    );
  }

  // ── Date formatting ──────────────────────────────────────────────────────

  String _formatDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';

  String _slotLabel(TimeSlot slot) {
    if (slot.specificDate != null) {
      final date = slot.specificDate!;
      return '${slot.day.name.capitalize()}, ${_formatDate(date)}';
    }
    return slot.day.name.capitalize();
  }

  // ── Slot bottom sheet ────────────────────────────────────────────────────

  Future<void> _showAddSlotSheet({int? editIndex}) async {
    FocusScope.of(context).unfocus();

    if (_isSpecialClass && _specialClassDates.isEmpty) {
      ScaffoldMessenger.of(context).showReplacingSnackBar(
        const SnackBar(content: Text('Please add at least one date under "Class Dates" before adding time slots.')),
      );
      return;
    }

    final timeFormat =
        Provider.of<TimeFormatProvider>(context, listen: false).timeFormat;

    final existing = editIndex != null ? _schedule[editIndex] : null;

    // State for the bottom sheet
    TimeOfDay startTime = existing?.startTime ?? TimeOfDay.now();
    TimeOfDay endTime = existing?.endTime ?? _defaultEndTime(startTime);
    final Set<DayOfWeek> selectedDays = existing != null && existing.specificDate == null
        ? {existing.day}
        : {};
    final Set<DateTime> selectedSpecialDates = existing != null && existing.specificDate != null
        ? {existing.specificDate!}
        : Set<DateTime>.from(_specialClassDates);

    LocationConfig? slotLocation;
    if (existing != null && existing.locationId != null) {
      try {
        slotLocation = _locations.firstWhere((l) => l.id == existing.locationId);
      } catch (_) {
        slotLocation = LocationConfig(
          id: existing.locationId!,
          name: existing.room ?? 'Unknown Room',
          block: existing.block,
        );
      }
    }

    bool timeError = _toMinutes(endTime) <= _toMinutes(startTime);

    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      barrierColor: Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withValues(alpha: 0.12)
          : null,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final colorScheme = Theme.of(ctx).colorScheme;

            void pickEnd() async {
              final picked = await _selectTime(
                context: ctx,
                initialTime: endTime,
                helpText: 'Select End Time',
              );
              if (picked == null) return;
              setSheetState(() {
                endTime = picked;
                timeError = _toMinutes(endTime) <= _toMinutes(startTime);
              });
            }

            void pickStart() async {
              final picked = await _selectTime(
                context: ctx,
                initialTime: startTime,
                helpText: 'Select Start Time',
              );
              if (picked == null) return;
              setSheetState(() {
                startTime = picked;
                // Auto-adjust end time if it becomes invalid
                if (_toMinutes(endTime) <= _toMinutes(startTime)) {
                  endTime = _defaultEndTime(startTime);
                }
                timeError = _toMinutes(endTime) <= _toMinutes(startTime);
              });

              // Automatically prompt for end time
              Future.delayed(const Duration(milliseconds: 300), () {
                if (ctx.mounted) {
                  pickEnd();
                }
              });
            }

            String fmtTime(TimeOfDay t) {
              if (timeFormat.index == 1) {
                return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
              }
              final h = t.hour == 0
                  ? 12
                  : (t.hour > 12 ? t.hour - 12 : t.hour);
              final period = t.hour < 12 ? 'AM' : 'PM';
              return '${h.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} $period';
            }

            Widget timeButton({
              required String label,
              required TimeOfDay time,
              required VoidCallback onTap,
              bool isError = false,
            }) {
              return InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 16),
                  decoration: BoxDecoration(
                    color: isError
                        ? colorScheme.errorContainer.withValues(alpha: 0.15)
                        : colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isError
                          ? colorScheme.error
                          : colorScheme.outlineVariant.withValues(alpha: 0.8),
                      width: 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 10,
                          color: isError
                              ? colorScheme.error
                              : colorScheme.onSurface.withValues(alpha: 0.5),
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            fmtTime(time),
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: isError
                                  ? colorScheme.error
                                  : colorScheme.onSurface,
                            ),
                          ),
                          Icon(
                            Icons.access_time_rounded,
                            size: 16,
                            color: isError
                                ? colorScheme.error
                                : colorScheme.onSurface.withValues(alpha: 0.35),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }

            final isWeekly = !_isSpecialClass;

            return Padding(
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 24),
                      decoration: BoxDecoration(
                        color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),

                  Text(
                    editIndex != null ? 'Edit Time Slot' : 'Add Time Slot',
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 24),

                  // Time pickers row
                  Row(
                    children: [
                      Expanded(
                        child: timeButton(
                          label: 'START TIME',
                          time: startTime,
                          onTap: pickStart,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: timeButton(
                          label: 'END TIME',
                          time: endTime,
                          onTap: pickEnd,
                          isError: timeError,
                        ),
                      ),
                    ],
                  ),

                  if (timeError) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: colorScheme.errorContainer.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.error_outline_rounded, color: colorScheme.error, size: 16),
                          const SizedBox(width: 8),
                          Text(
                            'End time must be after start time',
                            style: TextStyle(
                                color: colorScheme.error,
                                fontSize: 12,
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Weekly day picker
                  if (isWeekly) ...[
                    const SizedBox(height: 24),
                    const Text(
                      'Days of Week',
                      style: TextStyle(
                          fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: DayOfWeek.values.map((day) {
                        final selected = selectedDays.contains(day);
                        return ChoiceChip(
                          label: Text(
                            day.name.capitalize().substring(0, 3),
                            style: TextStyle(
                              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                              color: selected ? Colors.white : colorScheme.onSurface,
                            ),
                          ),
                          selected: selected,
                          onSelected: (val) {
                            setSheetState(() {
                              if (val) {
                                if (editIndex != null) {
                                  selectedDays.clear();
                                }
                                selectedDays.add(day);
                              } else {
                                selectedDays.remove(day);
                              }
                            });
                          },
                          selectedColor: _selectedColor,
                          backgroundColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
                          checkmarkColor: Colors.white,
                          showCheckmark: false,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: selected ? _selectedColor : colorScheme.outlineVariant.withValues(alpha: 0.5),
                              width: 1,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    if (selectedDays.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            Icon(Icons.warning_amber_rounded, color: colorScheme.error, size: 14),
                            const SizedBox(width: 6),
                            Text(
                              'Select at least one day',
                              style: TextStyle(
                                  color: colorScheme.error, fontSize: 12, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ),
                      ),
                  ] else ...[
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Dates for this class',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                        ),
                        if (editIndex == null && _specialClassDates.length > 1)
                          TextButton(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () {
                              setSheetState(() {
                                if (selectedSpecialDates.length == _specialClassDates.length) {
                                  selectedSpecialDates.clear();
                                } else {
                                  selectedSpecialDates.addAll(_specialClassDates);
                                }
                              });
                            },
                            child: Text(selectedSpecialDates.length == _specialClassDates.length ? 'Deselect All' : 'Select All'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: (_specialClassDates.toList()..sort()).map((date) {
                        final selected = selectedSpecialDates.any((d) => isSameDay(d, date));
                        return FilterChip(
                          label: Text(
                            DateFormat('MMM d (EEE)').format(date),
                            style: TextStyle(
                              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                              color: selected ? Colors.white : colorScheme.onSurface,
                            ),
                          ),
                          selected: selected,
                          onSelected: (val) {
                            setSheetState(() {
                              if (val) {
                                if (editIndex != null) {
                                  selectedSpecialDates.clear();
                                }
                                selectedSpecialDates.add(date);
                              } else {
                                selectedSpecialDates.removeWhere((d) => isSameDay(d, date));
                              }
                            });
                          },
                          selectedColor: _selectedColor,
                          backgroundColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.2),
                          checkmarkColor: Colors.white,
                          showCheckmark: false,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: selected ? _selectedColor : colorScheme.outlineVariant.withValues(alpha: 0.5),
                              width: 1,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    if (selectedSpecialDates.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            Icon(Icons.warning_amber_rounded, color: colorScheme.error, size: 14),
                            const SizedBox(width: 6),
                            Text(
                              'Select at least one date',
                              style: TextStyle(
                                  color: colorScheme.error, fontSize: 12, fontWeight: FontWeight.w500),
                            ),
                          ],
                        ),
                      ),
                  ],

                  // Class specific location
                  const SizedBox(height: 24),
                  DropdownButtonFormField<LocationConfig?>(
                    initialValue: slotLocation,
                    decoration: InputDecoration(
                      labelText: 'Class Location (Optional)',
                      hintText: 'Use Subject Default Location',
                      prefixIcon: Icon(Icons.pin_drop_outlined, color: colorScheme.onSurface.withValues(alpha: 0.4)),
                      filled: true,
                      fillColor: colorScheme.surfaceContainerLowest,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.5), width: 1),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: _selectedColor, width: 1.5),
                      ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    ),
                    items: [
                      DropdownMenuItem<LocationConfig?>(
                        value: null,
                        child: Text(
                          _selectedLocation != null
                              ? 'Default (${_selectedLocation!.name})'
                              : 'Default (Use Subject Location)',
                          style: TextStyle(color: colorScheme.onSurface.withValues(alpha: 0.8)),
                        ),
                      ),
                      ..._locations.map((loc) => DropdownMenuItem<LocationConfig?>(
                            value: loc,
                            child: Text('${loc.name}${loc.block != null && loc.block!.isNotEmpty ? " (${loc.block})" : ""}'),
                          )),
                    ],
                    onChanged: (val) {
                      setSheetState(() => slotLocation = val);
                    },
                  ),

                  const SizedBox(height: 32),

                  // Save button
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: _selectedColor,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shadowColor: Colors.transparent,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      onPressed: (timeError ||
                              (isWeekly && selectedDays.isEmpty) ||
                              (!isWeekly && selectedSpecialDates.isEmpty))
                          ? null
                          : () {
                              if (_isSpecialClass) {
                                setState(() {
                                  if (editIndex != null) {
                                    _schedule.removeAt(editIndex);
                                  }
                                  for (final date in selectedSpecialDates) {
                                    _schedule.add(TimeSlot(
                                      day: DayOfWeek.values[
                                          date.weekday - 1],
                                      startTime: startTime,
                                      endTime: endTime,
                                      specificDate: date,
                                      locationId: slotLocation?.id,
                                      room: slotLocation?.name,
                                      block: slotLocation?.block,
                                    ));
                                  }
                                  _sortSchedule();
                                });
                              } else {
                                setState(() {
                                  if (editIndex != null) {
                                    _schedule.removeAt(editIndex);
                                  }
                                  for (final day in selectedDays) {
                                    _schedule.add(TimeSlot(
                                      day: day,
                                      startTime: startTime,
                                      endTime: endTime,
                                      locationId: slotLocation?.id,
                                      room: slotLocation?.name,
                                      block: slotLocation?.block,
                                    ));
                                  }
                                  _sortSchedule();
                                });
                              }
                              Navigator.pop(ctx);
                            },
                      child: Text(
                        editIndex != null ? 'Update Slot' : 'Add Slot',
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
              ),
            );
          },
        );
      },
    );
  }

  // ── Special class date picker ────────────────────────────────────────────

  Future<void> _pickSpecialClassDate() async {
    FocusScope.of(context).unfocus();
    final now = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _specialClassDates.isEmpty ? now : _specialClassDates.last,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (!mounted || selected == null) return;
    final normalized = DateTime(selected.year, selected.month, selected.day);
    setState(() {
      _specialClassDates.add(normalized);
      _selectedColor = _pickRandomAvailableColor();
    });
  }

  // ── Color picker bottom sheet ────────────────────────────────────────────

  void _showColorPicker() {
    FocusScope.of(context).unfocus();
    final usedColorValues = _getUsedColorValuesForCurrentMode();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      barrierColor: Theme.of(context).brightness == Brightness.dark
          ? Colors.white.withValues(alpha: 0.12)
          : null,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final colorScheme = Theme.of(ctx).colorScheme;
            return Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 20),
                      decoration: BoxDecoration(
                        color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Text(
                    _isSpecialClass
                        ? 'Special Class Color'
                        : 'Subject Color',
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _isSpecialClass
                        ? 'Colors already used on this day are marked.'
                        : 'Colors already used by other subjects are marked.',
                    style: TextStyle(
                      fontSize: 13,
                      color: colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                  const SizedBox(height: 20),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 7,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      childAspectRatio: 1,
                    ),
                    itemCount: _activePalette.length,
                    itemBuilder: (ctx, index) {
                      final color = _activePalette[index];
                      final isSelected =
                          color.toARGB32() == _selectedColor.toARGB32();
                      final isUsed =
                          usedColorValues.contains(color.toARGB32());
                      return GestureDetector(
                        onTap: () {
                          setState(() => _selectedColor = color);
                          Navigator.pop(ctx);
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isSelected
                                  ? colorScheme.onSurface
                                  : Colors.transparent,
                              width: isSelected ? 3.5 : 0,
                            ),
                          ),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              if (isUsed)
                                Container(
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.4),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              if (isSelected)
                                const Icon(Icons.check,
                                    color: Colors.white, size: 16)
                              else if (isUsed)
                                Icon(Icons.close,
                                    color: Colors.white.withValues(alpha: 0.8),
                                    size: 14),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // ── Toggle special class ─────────────────────────────────────────────────

  void _toggleSpecialClass(bool enabled) {
    setState(() {
      _isSpecialClass = enabled;
      _schedule.clear();
      _specialClassDates.clear();
      _selectedColor = _pickRandomAvailableColor();
    });
  }

  // ── Elective options management ──────────────────────────────────────────

  void _toggleElective(bool val) {
    setState(() {
      _isElective = val;
      if (_isElective) {
        if (_electiveOptions.isEmpty) {
          final currentTypedName = _nameController.text.trim();
          final currentTypedAcronym = _acronymController.text.trim();

          final usedColors = _getUsedWeeklyColorValues();
          Color color1 = _selectedColor;
          Color color2 = weeklyClassColors.firstWhere(
            (c) => !usedColors.contains(c.toARGB32()) && c.toARGB32() != color1.toARGB32(),
            orElse: () => weeklyClassColors[(weeklyClassColors.indexOf(color1) + 1) % weeklyClassColors.length],
          );

          _electiveOptions.add(ElectiveOptionDraft(
            initialName: currentTypedName,
            initialAcronym: currentTypedAcronym,
            initialRoom: _selectedLocation?.name ?? '',
            initialBlock: _selectedLocation?.block ?? '',
            color: color1,
            selectedLocation: _selectedLocation,
          ));

          _electiveOptions.add(ElectiveOptionDraft(
            color: color2,
            initialRoom: _selectedLocation?.name ?? '',
            initialBlock: _selectedLocation?.block ?? '',
          ));

          _selectedElectiveOptionIndex = 0;
        }

        if (_electiveGroupController.text.trim().isNotEmpty) {
          _nameController.text = _electiveGroupController.text.trim();
        } else {
          _nameController.text = 'Elective 1';
        }
      } else {
        _electiveGroupController.text = _nameController.text.trim();
        if (_electiveOptions.isNotEmpty) {
          final chosen = _electiveOptions[_selectedElectiveOptionIndex.clamp(0, _electiveOptions.length - 1)];
          _nameController.text = chosen.nameController.text;
          _acronymController.text = chosen.acronymController.text;
          _selectedColor = chosen.color;
        }
      }
    });
  }

  void _addElectiveOption() {
    final usedColors = _getUsedWeeklyColorValues();
    final optionColors = _electiveOptions.map((e) => e.color.toARGB32()).toSet();

    Color nextColor = weeklyClassColors.firstWhere(
      (c) => !usedColors.contains(c.toARGB32()) && !optionColors.contains(c.toARGB32()),
      orElse: () => weeklyClassColors[(_electiveOptions.length * 2) % weeklyClassColors.length],
    );

    setState(() {
      _electiveOptions.add(ElectiveOptionDraft(
        color: nextColor,
        initialRoom: _selectedLocation?.name ?? '',
        initialBlock: _selectedLocation?.block ?? '',
      ));
    });
  }

  void _removeElectiveOption(int index) {
    if (_electiveOptions.length <= 1) return;
    setState(() {
      final removed = _electiveOptions.removeAt(index);
      removed.dispose();
      if (_selectedElectiveOptionIndex >= _electiveOptions.length) {
        _selectedElectiveOptionIndex = _electiveOptions.length - 1;
      }
    });
  }

  void _showColorPickerForOption(ElectiveOptionDraft opt) {
    final usedColors = _getUsedWeeklyColorValues();
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Select Color for Option', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          content: SizedBox(
            width: double.maxFinite,
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: weeklyClassColors.map((color) {
                final isSelected = color.toARGB32() == opt.color.toARGB32();
                final isUsed = usedColors.contains(color.toARGB32()) && !isSelected;
                return GestureDetector(
                  onTap: () {
                    setState(() {
                      opt.color = color;
                    });
                    Navigator.pop(ctx);
                  },
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: isSelected
                          ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2.5)
                          : null,
                    ),
                    padding: const EdgeInsets.all(3),
                    child: Container(
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: isUsed
                          ? Icon(Icons.close, color: Colors.white.withValues(alpha: 0.65), size: 12)
                          : (isSelected ? const Icon(Icons.check, color: Colors.white, size: 14) : null),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  // ── Save subject ─────────────────────────────────────────────────────────

  void _save() {
    FocusScope.of(context).unfocus();
    if (!_formKey.currentState!.validate()) return;

    if (_isElective) {
      final groupName = _nameController.text.trim();
      if (groupName.isEmpty) {
        ScaffoldMessenger.of(context).showReplacingSnackBar(
          const SnackBar(
            content: Text('Please enter an elective group name.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      if (_electiveOptions.isEmpty) {
        ScaffoldMessenger.of(context).showReplacingSnackBar(
          const SnackBar(
            content: Text('Please add at least one subject to this elective slot.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      for (int i = 0; i < _electiveOptions.length; i++) {
        final opt = _electiveOptions[i];
        if (opt.nameController.text.trim().isEmpty) {
          ScaffoldMessenger.of(context).showReplacingSnackBar(
            SnackBar(
              content: Text('Subject #${i + 1} name cannot be empty.'),
              backgroundColor: Colors.red,
            ),
          );
          return;
        }
      }

      if (_schedule.isEmpty) {
        ScaffoldMessenger.of(context).showReplacingSnackBar(
          const SnackBar(
            content: Text('Please add at least one time slot.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      _sortSchedule();

      final allOptions = _electiveOptions.map((opt) {
        final optName = opt.nameController.text.trim();
        final optAcronym = opt.acronymController.text.trim().isNotEmpty
            ? opt.acronymController.text.trim()
            : optName.acronymFromName();
        final optRoom = opt.roomController.text.trim().isNotEmpty
            ? opt.roomController.text.trim()
            : (opt.selectedLocation?.name ?? _selectedLocation?.name);
        final optBlock = opt.blockController.text.trim().isNotEmpty
            ? opt.blockController.text.trim()
            : (opt.selectedLocation?.block ?? _selectedLocation?.block);
        final optLocId = opt.selectedLocation?.id ?? _selectedLocation?.id;

        return ElectiveOption(
          id: opt.id,
          name: optName,
          acronym: optAcronym,
          color: opt.color,
          locationId: optLocId,
          room: optRoom,
          block: optBlock,
        );
      }).toList();

      final chosenIdx = _selectedElectiveOptionIndex.clamp(0, allOptions.length - 1);
      final chosen = allOptions[chosenIdx];

      Provider.of<SubjectProvider>(context, listen: false).addSubject(
        Subject(
          name: chosen.name,
          acronym: chosen.acronym,
          color: chosen.color,
          schedule: _schedule,
          targetAttendance: _targetAttendance,
          locationId: chosen.locationId,
          room: chosen.room,
          block: chosen.block,
          isElective: true,
          electiveGroupName: groupName,
          electiveOptions: allOptions,
        ),
      );

      Navigator.pop(context);
      return;
    }

    final name = _nameController.text.trim();
    final acronymRaw = _acronymController.text.trim();
    final acronym =
        acronymRaw.isEmpty ? name.acronymFromName() : acronymRaw;

    if (_schedule.isEmpty) {
      ScaffoldMessenger.of(context).showReplacingSnackBar(
        const SnackBar(
          content: Text('Please add at least one time slot.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_isSpecialClass && _specialClassDates.isEmpty) {
      ScaffoldMessenger.of(context).showReplacingSnackBar(
        const SnackBar(
          content: Text('Please select at least one date for the special class.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    if (_isSpecialClass) {
      final usedSpecialColors = _getUsedColorValuesForCurrentMode();
      if (usedSpecialColors.contains(_selectedColor.toARGB32())) {
        ScaffoldMessenger.of(context).showReplacingSnackBar(
          const SnackBar(
            content: Text(
                'This color is already used by another special class on one of these days.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
    } else {
      final usedWeeklyColors = _getUsedWeeklyColorValues();
      if (usedWeeklyColors.contains(_selectedColor.toARGB32())) {
        ScaffoldMessenger.of(context).showReplacingSnackBar(
          const SnackBar(
            content:
                Text('This color is already used by another subject.'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }
    }

    _sortSchedule();
    Provider.of<SubjectProvider>(context, listen: false).addSubject(
      Subject(
        name: name,
        acronym: acronym,
        color: _selectedColor,
        schedule: _schedule,
        targetAttendance: _targetAttendance,
        locationId: _selectedLocation?.id,
        room: _selectedLocation?.name,
        block: _selectedLocation?.block,
        isElective: _isElective,
        electiveGroupName: _isElective ? _electiveGroupController.text.trim() : null,
      ),
    );

    Navigator.pop(context);
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final tutorialController = Provider.of<TutorialController>(context, listen: false);
    tutorialController.registerKey('key_subject_name', _subjectNameKey);
    tutorialController.registerKey('key_location_dropdown', _locationDropdownKey);
    tutorialController.registerKey('key_special_toggle', _specialToggleKey);
    tutorialController.registerKey('key_add_slot', _addSlotKey);
    tutorialController.registerKey('key_save_subject', _saveSubjectKey);

    final colorScheme = Theme.of(context).colorScheme;
    final timeFormat = Provider.of<TimeFormatProvider>(context).timeFormat;

    return TutorialOverlay(
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Add New Subject'),
          centerTitle: false,
          elevation: 0,
          actions: [
            KeyedSubtree(
              key: _saveSubjectKey,
              child: TextButton(
                onPressed: _save,
                child: const Text(
                  'Save',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: GestureDetector(
          onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
          behavior: HitTestBehavior.opaque,
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
              children: [
                // ── Elective Slot Toggle ──────────────────────────────────
                _buildElectiveToggle(colorScheme),
                const SizedBox(height: 16),

                // ── Subject Name & Acronym fields ───────────────────────────
                KeyedSubtree(
                  key: _subjectNameKey,
                  child: Column(
                    children: [
                      TextFormField(
                        controller: _nameController,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: _isElective ? TextInputAction.done : TextInputAction.next,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                        decoration: InputDecoration(
                          labelText: _isElective ? 'Elective Group Name' : 'Subject Name',
                          hintText: _isElective ? 'e.g., Professional Elective I, Open Elective' : 'e.g., Mathematics, Physics',
                          helperText: _isElective ? 'The group name for this shared timetable slot' : null,
                          filled: true,
                          fillColor: colorScheme.surfaceContainerLowest,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.5), width: 1),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide(color: _selectedColor, width: 1.5),
                          ),
                          errorBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide(color: colorScheme.error, width: 1),
                          ),
                          focusedErrorBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide(color: colorScheme.error, width: 1.5),
                          ),
                          prefixIcon: Icon(_isElective ? Icons.category_rounded : Icons.book_rounded, color: colorScheme.onSurface.withValues(alpha: 0.4)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                        ),
                        validator: (v) =>
                            v == null || v.trim().isEmpty
                                ? (_isElective ? 'Elective group name is required' : 'Subject name is required')
                                : null,
                      ),
                      if (!_isElective) ...[
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _acronymController,
                          textCapitalization: TextCapitalization.characters,
                          textInputAction: TextInputAction.done,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                          decoration: InputDecoration(
                            labelText: 'Acronym (Optional)',
                            hintText: 'e.g., MTH, PHY',
                            helperText: 'Leave empty to auto-generate',
                            helperStyle: TextStyle(color: colorScheme.onSurface.withValues(alpha: 0.45)),
                            filled: true,
                            fillColor: colorScheme.surfaceContainerLowest,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.5), width: 1),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: _selectedColor, width: 1.5),
                            ),
                            prefixIcon: Icon(Icons.label_rounded, color: colorScheme.onSurface.withValues(alpha: 0.4)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                          ),
                        ),
                      ],
                      if (_isElective) ...[
                        const SizedBox(height: 16),
                        _buildElectiveOptionsSection(colorScheme),
                      ],
                      const SizedBox(height: 16),
                      // ── Target Attendance Percentage ───────────────────────
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerLowest,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                            width: 1,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.track_changes_rounded,
                                      size: 20,
                                      color: colorScheme.onSurface.withValues(alpha: 0.4),
                                    ),
                                    const SizedBox(width: 12),
                                    const Text(
                                      'Target Attendance',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15,
                                      ),
                                    ),
                                  ],
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: colorScheme.primary.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    '$_targetAttendance%',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Slider(
                              value: _targetAttendance.toDouble(),
                              min: 50,
                              max: 100,
                              divisions: 50,
                              label: '$_targetAttendance%',
                              onChanged: (val) {
                                final newTarget = val.round();
                                if (newTarget != _targetAttendance) {
                                  HapticFeedback.vibrate();
                                  setState(() {
                                    _targetAttendance = newTarget;
                                  });
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // ── Class Location Dropdown ──────────────────────────────────
                KeyedSubtree(
                  key: _locationDropdownKey,
                  child: Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<LocationConfig?>(
                          initialValue: _loadingLocations ? null : _selectedLocation,
                          decoration: InputDecoration(
                            labelText: 'Default Subject Location (Optional)',
                            helperText: 'Applies to all classes unless overridden per class slot.',
                            hintText: _loadingLocations ? 'Loading...' : 'Select a room / location',
                            hintStyle: TextStyle(color: Colors.grey.shade500),
                            prefixIcon: Icon(Icons.pin_drop_outlined, color: colorScheme.onSurface.withValues(alpha: 0.4)),
                            filled: true,
                            fillColor: colorScheme.surfaceContainerLowest,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.5), width: 1),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: _selectedColor, width: 1.5),
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                          ),
                          items: [
                            const DropdownMenuItem<LocationConfig?>(
                              value: null,
                              child: Text('No location'),
                            ),
                            ..._locations.map((loc) => DropdownMenuItem<LocationConfig?>(
                              value: loc,
                              child: Text('${loc.name}${loc.block != null ? " (${loc.block})" : ""}'),
                            )),
                          ],
                          onChanged: _loadingLocations ? null : (val) {
                            setState(() => _selectedLocation = val);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        icon: const Icon(Icons.add_location_alt_outlined),
                        tooltip: 'Manage locations',
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const LocationManagerScreen()),
                          );
                          _loadLocations();
                        },
                      ),
                    ],
                  ),
                ),

              if (!_isElective) ...[
                const SizedBox(height: 28),
                _buildColorRow(colorScheme),
                const SizedBox(height: 28),
                KeyedSubtree(
                  key: _specialToggleKey,
                  child: _buildSpecialClassSection(colorScheme),
                ),
              ],

              const SizedBox(height: 32),

              // ── Schedule section ────────────────────────────────────────
              KeyedSubtree(
                key: _addSlotKey,
                child: _buildScheduleSection(colorScheme, timeFormat),
              ),

              const SizedBox(height: 80),
            ],
          ),
        ),
      ),
    ),
  );
}

  Widget _buildColorRow(ColorScheme colorScheme) {
    final usedColorValues = _getUsedColorValuesForCurrentMode();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.palette_rounded, size: 18, color: colorScheme.onSurface.withValues(alpha: 0.6)),
            const SizedBox(width: 8),
            const Text('Color Palette',
                style:
                    TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
            const Spacer(),
            TextButton(
              onPressed: _showColorPicker,
              style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              child: const Text('All Colors', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _activePalette.length,
            separatorBuilder: (context, index) => const SizedBox(width: 10),
            itemBuilder: (ctx, index) {
              final color = _activePalette[index];
              final isSelected =
                  color.toARGB32() == _selectedColor.toARGB32();
              final isUsed =
                  usedColorValues.contains(color.toARGB32());
              return GestureDetector(
                onTap: () => setState(() => _selectedColor = color),
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: isSelected
                        ? Border.all(color: colorScheme.onSurface, width: 2)
                        : null,
                  ),
                  padding: const EdgeInsets.all(3),
                  child: Container(
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: isUsed && !isSelected
                        ? Icon(Icons.close,
                            color: Colors.white.withValues(alpha: 0.65),
                            size: 12)
                        : null,
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }


  Widget _buildElectiveToggle(ColorScheme colorScheme) {
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: _isElective
              ? colorScheme.primary.withValues(alpha: 0.5)
              : colorScheme.outlineVariant.withValues(alpha: 0.4),
          width: 1,
        ),
      ),
      child: SwitchListTile.adaptive(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        title: const Text('Elective Slot (Multiple Subjects)', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
        subtitle: Text(
          'Define multiple course choices sharing this timetable slot',
          style: TextStyle(fontSize: 12, color: colorScheme.onSurface.withValues(alpha: 0.5)),
        ),
        secondary: Icon(
          Icons.tune_rounded,
          color: _isElective ? colorScheme.primary : colorScheme.onSurface.withValues(alpha: 0.4),
        ),
        value: _isElective,
        onChanged: _toggleElective,
      ),
    );
  }

  Widget _buildElectiveOptionsSection(ColorScheme colorScheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Elective Course Options (${_electiveOptions.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            OutlinedButton.icon(
              onPressed: _addElectiveOption,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add Subject'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                visualDensity: VisualDensity.compact,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colorScheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colorScheme.primary.withValues(alpha: 0.2)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 18, color: colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Select your enrolled subject using the radio button. It will be tracked as your active class across AttendMate. All options and locations are included when sharing the timetable.',
                  style: TextStyle(fontSize: 12, color: colorScheme.onSurface.withValues(alpha: 0.8), height: 1.3),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ...List.generate(_electiveOptions.length, (index) {
          final opt = _electiveOptions[index];
          final isSelected = _selectedElectiveOptionIndex == index;
          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isSelected
                    ? colorScheme.primary
                    : colorScheme.outlineVariant.withValues(alpha: 0.4),
                width: isSelected ? 1.5 : 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Radio<int>(
                      value: index,
                      groupValue: _selectedElectiveOptionIndex,
                      onChanged: (val) {
                        setState(() => _selectedElectiveOptionIndex = val ?? 0);
                      },
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _selectedElectiveOptionIndex = index),
                        child: Text(
                          isSelected
                              ? 'My Enrolled Elective (Active)'
                              : 'Elective Option #${index + 1}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                            color: isSelected ? colorScheme.primary : colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                    if (_electiveOptions.length > 1)
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                        tooltip: 'Remove option',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => _removeElectiveOption(index),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    GestureDetector(
                      onTap: () => _showColorPickerForOption(opt),
                      child: Tooltip(
                        message: 'Tap to change color',
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: opt.color,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: [
                              BoxShadow(
                                color: opt.color.withValues(alpha: 0.4),
                                blurRadius: 4,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Icon(Icons.color_lens_outlined, size: 16, color: Colors.white),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: opt.nameController,
                        textCapitalization: TextCapitalization.words,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                        decoration: InputDecoration(
                          labelText: 'Subject Name',
                          hintText: 'e.g., Machine Learning',
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: TextFormField(
                        controller: opt.acronymController,
                        textCapitalization: TextCapitalization.characters,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                        decoration: InputDecoration(
                          labelText: 'Acronym',
                          hintText: 'e.g., ML',
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextFormField(
                        controller: opt.roomController,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Room Number (Optional)',
                          hintText: 'e.g., 301, Lab 2',
                          prefixIcon: const Icon(Icons.meeting_room_outlined, size: 16),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: TextFormField(
                        controller: opt.blockController,
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                          labelText: 'Block',
                          hintText: 'e.g., Block A',
                          prefixIcon: const Icon(Icons.apartment_outlined, size: 16),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildSpecialClassSection(ColorScheme colorScheme) {
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.4), width: 1),
      ),
      child: Column(
        children: [
          SwitchListTile.adaptive(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            title: const Text('Special Class (One-Day or Multi-Day)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            subtitle: Text(
              'Does not repeat weekly — select arbitrary dates with or without gaps',
              style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurface.withValues(alpha: 0.5)),
            ),
            secondary: Icon(Icons.event_note_rounded,
                color: _isSpecialClass ? _selectedColor : colorScheme.onSurface.withValues(alpha: 0.4)),
            value: _isSpecialClass,
            onChanged: _toggleSpecialClass,
          ),
          if (_isSpecialClass) ...[
            Divider(
                height: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.4)),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Class Dates (${_specialClassDates.length})',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      OutlinedButton.icon(
                        onPressed: _pickSpecialClassDate,
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add Date'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_specialClassDates.isEmpty)
                    InkWell(
                      onTap: _pickSpecialClassDate,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: colorScheme.outlineVariant.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.calendar_today_rounded, size: 16, color: colorScheme.primary),
                            const SizedBox(width: 8),
                            Text(
                              'Tap "+ Add Date" to select dates',
                              style: TextStyle(
                                fontSize: 13,
                                color: colorScheme.onSurface.withValues(alpha: 0.7),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: (_specialClassDates.toList()..sort()).map((date) {
                        return InputChip(
                          avatar: Icon(Icons.calendar_today_rounded, size: 14, color: _selectedColor),
                          label: Text(
                            DateFormat('MMM d, y (EEE)').format(date),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                          onDeleted: () {
                            setState(() {
                              _specialClassDates.remove(date);
                              _schedule.removeWhere((s) => s.specificDate != null && isSameDay(s.specificDate!, date));
                              _sortSchedule();
                            });
                          },
                          deleteIconColor: colorScheme.error,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(
                              color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildScheduleSection(ColorScheme colorScheme, dynamic timeFormat) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.schedule_rounded, size: 18, color: colorScheme.onSurface.withValues(alpha: 0.6)),
            const SizedBox(width: 8),
            const Text(
              'Schedule',
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.bold),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: () => _showAddSlotSheet(),
              icon: const Icon(Icons.add_rounded, size: 14),
              label: const Text('Add Slot', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_schedule.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 36),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                width: 1,
              ),
            ),
            child: Column(
              children: [
                Icon(Icons.calendar_view_week_rounded,
                    size: 32,
                    color:
                        colorScheme.onSurface.withValues(alpha: 0.25)),
                const SizedBox(height: 10),
                Text(
                  _isSpecialClass
                      ? 'No time slots added.'
                      : 'No schedule added yet.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color:
                        colorScheme.onSurface.withValues(alpha: 0.4),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _schedule.length,
            separatorBuilder: (context, index) => const SizedBox(height: 10),
            itemBuilder: (ctx, index) {
              final slot = _schedule[index];
              return _buildSlotCard(slot, index, colorScheme, timeFormat);
            },
          ),
      ],
    );
  }

  Widget _buildSlotCard(TimeSlot slot, int index, ColorScheme colorScheme,
      dynamic timeFormat) {
    return Dismissible(
      key: ValueKey('${slot.day.index}-${slot.startTime.hour}-${slot.startTime.minute}-$index'),
      direction: DismissDirection.endToStart,
      onDismissed: (_) {
        setState(() => _schedule.removeAt(index));
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: Colors.red.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Icon(Icons.delete_rounded, color: Colors.red),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.4), width: 1),
        ),
        child: Row(
          children: [
            const SizedBox(width: 16),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _slotLabel(slot),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      slot.formatTimeRange(timeFormat) +
                          (slot.room != null
                              ? ' • ${slot.room}${slot.block != null && slot.block!.isNotEmpty ? " (${slot.block})" : ""}'
                              : (_selectedLocation != null ? ' • Default (${_selectedLocation!.name})' : '')),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: colorScheme.onSurface.withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              icon: Icon(Icons.edit_rounded, size: 18, color: colorScheme.onSurface.withValues(alpha: 0.5)),
              tooltip: 'Edit',
              onPressed: () => _showAddSlotSheet(editIndex: index),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded, size: 18, color: Colors.red),
              tooltip: 'Delete',
              onPressed: () =>
                  setState(() => _schedule.removeAt(index)),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}
