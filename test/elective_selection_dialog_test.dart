import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:attendmate/features/subject/elective_selection_dialog.dart';
import 'package:attendmate/features/subject/subject_model.dart';

void main() {
  testWidgets('ElectiveSelectionDialog renders PE-5 and OE-2 with long titles without overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final slots = [
      ElectiveSlot(
        id: 'pe5',
        name: 'PE - 5',
        subjects: [
          Subject(
            name: 'Block chain Technology and Applications',
            acronym: 'BCTA',
            color: const Color(0xFFE91E63),
            schedule: [
              TimeSlot(day: DayOfWeek.monday, startTime: const TimeOfDay(hour: 10, minute: 40), endTime: const TimeOfDay(hour: 11, minute: 35)),
              TimeSlot(day: DayOfWeek.thursday, startTime: const TimeOfDay(hour: 10, minute: 40), endTime: const TimeOfDay(hour: 11, minute: 35)),
              TimeSlot(day: DayOfWeek.friday, startTime: const TimeOfDay(hour: 10, minute: 40), endTime: const TimeOfDay(hour: 11, minute: 35)),
            ],
          ),
          Subject(
            name: 'Natural Language Processing and conversational AI',
            acronym: 'NLP & CAI',
            color: const Color(0xFF9C27B0),
            schedule: [
              TimeSlot(day: DayOfWeek.monday, startTime: const TimeOfDay(hour: 10, minute: 40), endTime: const TimeOfDay(hour: 11, minute: 35)),
            ],
          ),
        ],
      ),
      ElectiveSlot(
        id: 'oe2',
        name: 'OE - 2',
        subjects: [
          Subject(
            name: 'Sustainable Business Strategy for Future Leaders',
            acronym: 'SBSFL',
            color: const Color(0xFF00BCD4),
            schedule: [
              TimeSlot(day: DayOfWeek.thursday, startTime: const TimeOfDay(hour: 13, minute: 30), endTime: const TimeOfDay(hour: 16, minute: 15)),
            ],
          ),
          Subject(
            name: 'AI Techniques, Causal Inference & Business Optimization',
            acronym: 'AITC & BO',
            color: const Color(0xFFFFC107),
            schedule: [
              TimeSlot(day: DayOfWeek.thursday, startTime: const TimeOfDay(hour: 13, minute: 30), endTime: const TimeOfDay(hour: 16, minute: 15)),
            ],
          ),
          Subject(
            name: 'Introduction to Business Analytics and Information Economics',
            acronym: 'IBA&IE',
            color: const Color(0xFFF44336),
            schedule: [
              TimeSlot(day: DayOfWeek.thursday, startTime: const TimeOfDay(hour: 13, minute: 30), endTime: const TimeOfDay(hour: 16, minute: 15)),
            ],
          ),
        ],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: ElectiveSelectionDialog(electiveSlots: slots),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('PE - 5'), findsOneWidget);
    expect(find.text('OE - 2'), findsOneWidget);
    expect(find.text('Skip / Not enrolled in this elective'), findsNWidgets(2));

    // Confirm slot header name renders horizontally (height < 40px, not vertically stacked)
    final pe5Size = tester.getSize(find.text('PE - 5'));
    expect(pe5Size.height, lessThan(40));
    expect(pe5Size.width, greaterThan(40));
  });
}
