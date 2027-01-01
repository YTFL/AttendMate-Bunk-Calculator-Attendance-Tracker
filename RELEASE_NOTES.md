# AttendMate 2.4.1 — Hotfix Release Notes

**Release Date:** 2027-01-01  
**Version:** 2.4.1  
**Build Number:** 34  
**Platform:** Android  
**Minimum Android Version:** 7.0 (API 24)

---

**Important Notice for v2.4.0 Users — Do Not Use "Install Now"**  
`v2.4.0` has a bug that breaks the in-app installer, so tapping **Install Now** below will fail with *"Failed to launch installer."*  
Please download and install `v2.4.1` manually using the link below instead (in-app updates will work normally again after upgrading):  
[Download AttendMate v2.4.1 from GitHub Releases](https://github.com/YTFL/AttendMate-Bunk-Calculator-Attendance-Tracker/releases/tag/v2.4.1)

---

### Fixed
- **Elective Selection & Import Dialog UI**:
  - Widened `Select Elective Preferences` and `Import Shared Semester` dialogs (`insetPadding: 16dp`) for comfortable reading on phone screens.
  - Fixed elective slot headers crushing short group names vertically (e.g. `PE - 5` wrapping one letter per line) next to long schedule pills by stacking the schedule badge cleanly underneath.
  - Moved course acronym badges and room/block metadata below the course title so long elective names don't squeeze into 4–5 narrow lines.
  - Fixed `"Skip / Not enrolled in this elective"` text overflowing and clipping off the right edge of the dialog.
  - Wrapped `Semester Dates` and `Included Subjects` header rows in `Import Shared Semester` to prevent horizontal overflow on narrower screens.
- **Unreadable Import Parsing Error in Dark Mode**:
  - Fixed dark error message text on the tinted error banner in both Timetable Import and Attendance Import screens so parsing errors are clearly legible in dark and light modes.
- **In-App Update Installer & Re-Download Bug**:
  - Fixed `"Failed to launch installer"` on Android (the update APK was saved to `app_flutter/`, which `FileProvider` didn't expose; moved to `cacheDir` and launched the Package Installer directly).
  - Tapping **Install Now** again after granting permission or retrying now reuses the already-downloaded APK for that version instead of re-downloading it from scratch.
