package com.ytfl.attendmate

import android.content.Context
import android.content.Intent
import android.content.ActivityNotFoundException
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import android.provider.CalendarContract
import android.content.ContentValues
import android.content.ContentResolver
import android.content.ContentUris
import android.content.ContentProviderOperation
import android.os.Bundle

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.attendmate.app/update"
    private val BUILD_CONFIG_CHANNEL = "com.attendmate.app/build_config"
    private val BATTERY_OPTIMIZATION_CHANNEL = "com.attendmate.app/battery_optimization"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BUILD_CONFIG_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getGoogleClientId" -> result.success(BuildConfig.GOOGLE_CLIENT_ID)
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BATTERY_OPTIMIZATION_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isIgnoringBatteryOptimizations" -> {
                    try {
                        result.success(isIgnoringBatteryOptimizations())
                    } catch (e: Exception) {
                        result.error("ERROR", e.message, null)
                    }
                }
                "requestIgnoreBatteryOptimizations" -> {
                    try {
                        result.success(requestIgnoreBatteryOptimizations())
                    } catch (e: Exception) {
                        result.error("ERROR", e.message, null)
                    }
                }
                "openBatteryOptimizationSettings" -> {
                    try {
                        result.success(openBatteryOptimizationSettings())
                    } catch (e: Exception) {
                        result.error("ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val CALENDAR_CHANNEL = "com.attendmate.app/calendar"
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CALENDAR_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "pruneAttendMateEvents" -> {
                    val calendarId = call.argument<String>("calendarId")
                    try {
                        val count = pruneAttendMateEvents(calendarId)
                        result.success(count)
                    } catch (e: Exception) {
                        result.error("PRUNE_ERROR", e.message, null)
                    }
                }
                "deleteEvent" -> {
                    val eventId = call.argument<String>("eventId")
                    if (eventId != null) {
                        try {
                            val deleted = deleteCalendarEvent(eventId)
                            result.success(deleted)
                        } catch (e: Exception) {
                            result.error("DELETE_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "eventId is required", null)
                    }
                }
                "deleteEvents" -> {
                    val eventIds = call.argument<List<String>>("eventIds")
                    if (eventIds != null) {
                        try {
                            val count = deleteCalendarEvents(eventIds)
                            result.success(count)
                        } catch (e: Exception) {
                            result.error("DELETE_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "eventIds is required", null)
                    }
                }
                "setEventColor" -> {
                    val eventId = call.argument<String>("eventId")
                    val color = call.argument<Number>("color")?.toInt()
                    if (eventId != null && color != null) {
                        try {
                            val updated = setCalendarEventColor(eventId, color)
                            result.success(updated)
                        } catch (e: Exception) {
                            result.error("COLOR_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "eventId and color are required", null)
                    }
                }
                "updateEvent" -> {
                    val eventId = call.argument<String>("eventId")
                    val title = call.argument<String>("title")
                    val description = call.argument<String>("description")
                    val location = call.argument<String>("location")
                    val startMillis = call.argument<Number>("startMillis")?.toLong()
                    val endMillis = call.argument<Number>("endMillis")?.toLong()
                    val isRecurring = call.argument<Boolean>("isRecurring") ?: false
                    if (eventId != null && title != null && startMillis != null && endMillis != null) {
                        try {
                            val updated = updateCalendarEvent(
                                eventId = eventId,
                                title = title,
                                description = description,
                                location = location,
                                startMillis = startMillis,
                                endMillis = endMillis,
                                isRecurring = isRecurring,
                            )
                            result.success(updated)
                        } catch (e: Exception) {
                            result.error("UPDATE_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "eventId, title, startMillis, and endMillis are required", null)
                    }
                }
                "syncEventExceptions" -> {
                    val eventId = call.argument<String>("eventId")
                    val rawTimestamps = call.argument<List<Number>>("excludedTimestamps")
                    if (eventId != null) {
                        try {
                            val timestamps = rawTimestamps?.map { it.toLong() } ?: emptyList()
                            val updated = syncCalendarEventExceptions(eventId, timestamps)
                            result.success(updated)
                        } catch (e: Exception) {
                            result.error("EXCEPTION_SYNC_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "eventId is required", null)
                    }
                }
                "triggerCalendarSync" -> {
                    val calendarId = call.argument<String>("calendarId")
                    try {
                        triggerCalendarSync(calendarId)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SYNC_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "installAPK" -> {
                    val apkPath = call.argument<String>("apkPath")
                    if (apkPath != null) {
                        try {
                            val status = installAPK(apkPath)
                            result.success(status)
                        } catch (e: Exception) {
                            result.error("INSTALL_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "APK path is required", null)
                    }
                }
                "openFile" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath != null) {
                        try {
                            val opened = openFile(filePath)
                            result.success(opened)
                        } catch (e: Exception) {
                            result.error("OPEN_ERROR", e.message, null)
                        }
                    } else {
                        result.error("INVALID_ARGUMENTS", "File path is required", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun installAPK(apkPath: String): String {
        val file = File(apkPath)
        if (!file.exists()) {
            throw Exception("APK file not found: $apkPath")
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (!packageManager.canRequestPackageInstalls()) {
                val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                    data = Uri.parse("package:$packageName")
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                }
                startActivity(intent)
                return "permission_required"
            }
        }

        val uri: Uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            FileProvider.getUriForFile(
                this,
                "${packageName}.fileprovider",
                file
            )
        } else {
            Uri.fromFile(file)
        }

        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        return try {
            startActivity(intent)
            "installer_started"
        } catch (e: ActivityNotFoundException) {
            try {
                val chooser = Intent.createChooser(intent, "Install update")
                chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(chooser)
                "installer_started"
            } catch (_: ActivityNotFoundException) {
                "installer_not_found"
            }
        }
    }

    private fun openFile(filePath: String): Boolean {
        val file = File(filePath)
        if (!file.exists()) {
            throw Exception("File not found: $filePath")
        }

        val uri: Uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            FileProvider.getUriForFile(
                this,
                "${packageName}.fileprovider",
                file
            )
        } else {
            Uri.fromFile(file)
        }

        val mimeType = when (file.extension.lowercase()) {
            "pdf" -> "application/pdf"
            "json" -> "application/json"
            "csv" -> "text/csv"
            "txt" -> "text/plain"
            else -> "*/*"
        }

        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        return try {
            val chooser = Intent.createChooser(intent, "Open file")
            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(chooser)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
            val isIgnoring = powerManager?.isIgnoringBatteryOptimizations(packageName) ?: true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as? android.app.ActivityManager
                val isRestricted = activityManager?.isBackgroundRestricted ?: false
                return isIgnoring && !isRestricted
            }
            return isIgnoring
        }
        return true
    }

    private fun requestIgnoreBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (isIgnoringBatteryOptimizations()) {
                return true
            }
            return try {
                val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:$packageName")
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                }
                startActivity(intent)
                true
            } catch (e: Exception) {
                e.printStackTrace()
                openBatteryOptimizationSettings()
            }
        }
        return true
    }

    private fun openBatteryOptimizationSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            e.printStackTrace()
            try {
                val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                }
                startActivity(intent)
                true
            } catch (ex: Exception) {
                ex.printStackTrace()
                false
            }
        }
    }

    private fun deleteCalendarEvent(eventId: String): Boolean {
        return try {
            val idLong = eventId.toLongOrNull() ?: return false
            val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, idLong)
            val rows = contentResolver.delete(uri, null, null)
            rows > 0
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }

    private fun deleteCalendarEvents(eventIds: List<String>): Int {
        if (eventIds.isEmpty()) return 0
        var totalDeleted = 0
        try {
            val ops = ArrayList<ContentProviderOperation>()
            for (idStr in eventIds) {
                val idLong = idStr.toLongOrNull() ?: continue
                val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, idLong)
                ops.add(ContentProviderOperation.newDelete(uri).build())
                if (ops.size >= 100) {
                    val results = contentResolver.applyBatch(CalendarContract.AUTHORITY, ops)
                    totalDeleted += results.count { (it.count ?: 0) > 0 }
                    ops.clear()
                }
            }
            if (ops.isNotEmpty()) {
                val results = contentResolver.applyBatch(CalendarContract.AUTHORITY, ops)
                totalDeleted += results.count { (it.count ?: 0) > 0 }
                ops.clear()
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return totalDeleted
    }

    private fun pruneAttendMateEvents(calendarId: String?): Int {
        return try {
            val projection = arrayOf(CalendarContract.Events._ID)
            val whereClause: String
            val selectionArgs: Array<String>
            if (calendarId != null && calendarId.isNotEmpty()) {
                whereClause = "${CalendarContract.Events.CALENDAR_ID} = ? AND ${CalendarContract.Events.DELETED} = 0 AND (${CalendarContract.Events.DESCRIPTION} LIKE ? OR ${CalendarContract.Events.TITLE} LIKE ?)"
                selectionArgs = arrayOf(calendarId, "%AttendMate%", "%AttendMate%")
            } else {
                whereClause = "${CalendarContract.Events.DELETED} = 0 AND (${CalendarContract.Events.DESCRIPTION} LIKE ? OR ${CalendarContract.Events.TITLE} LIKE ?)"
                selectionArgs = arrayOf("%AttendMate%", "%AttendMate%")
            }

            val eventIds = mutableListOf<Long>()
            contentResolver.query(
                CalendarContract.Events.CONTENT_URI,
                projection,
                whereClause,
                selectionArgs,
                null
            )?.use { cursor ->
                val idIndex = cursor.getColumnIndex(CalendarContract.Events._ID)
                while (cursor.moveToNext()) {
                    eventIds.add(cursor.getLong(idIndex))
                }
            }

            if (eventIds.isEmpty()) {
                return 0
            }

            var totalDeleted = 0
            // Also include any exception rows linked via ORIGINAL_ID so no orphans remain
            val exceptionIds = mutableListOf<Long>()
            for (chunk in eventIds.chunked(100)) {
                val placeholders = chunk.joinToString(",") { "?" }
                val exArgs = chunk.map { it.toString() }.toTypedArray()
                contentResolver.query(
                    CalendarContract.Events.CONTENT_URI,
                    arrayOf(CalendarContract.Events._ID),
                    "${CalendarContract.Events.ORIGINAL_ID} IN ($placeholders) AND ${CalendarContract.Events.DELETED} = 0",
                    exArgs,
                    null
                )?.use { cursor ->
                    val idIdx = cursor.getColumnIndex(CalendarContract.Events._ID)
                    while (cursor.moveToNext()) {
                        exceptionIds.add(cursor.getLong(idIdx))
                    }
                }
            }
            val allIdsToDelete = (exceptionIds + eventIds).distinct()

            val ops = ArrayList<ContentProviderOperation>()
            for (id in allIdsToDelete) {
                val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id)
                ops.add(ContentProviderOperation.newDelete(uri).build())
                if (ops.size >= 100) {
                    val results = contentResolver.applyBatch(CalendarContract.AUTHORITY, ops)
                    totalDeleted += results.count { (it.count ?: 0) > 0 }
                    ops.clear()
                }
            }
            if (ops.isNotEmpty()) {
                val results = contentResolver.applyBatch(CalendarContract.AUTHORITY, ops)
                totalDeleted += results.count { (it.count ?: 0) > 0 }
                ops.clear()
            }

            triggerCalendarSync(calendarId)
            totalDeleted
        } catch (e: Exception) {
            e.printStackTrace()
            0
        }
    }

    data class GoogleColor(val key: String, val color: Int)

    private val GOOGLE_CALENDAR_PALETTE = listOf(
        GoogleColor("1", 0xFF7986CB.toInt()), // Lavender
        GoogleColor("2", 0xFF33B679.toInt()), // Sage
        GoogleColor("3", 0xFF8E24AA.toInt()), // Grape
        GoogleColor("4", 0xFFE67C73.toInt()), // Flamingo
        GoogleColor("5", 0xFFF6BF26.toInt()), // Banana
        GoogleColor("6", 0xFFF4511E.toInt()), // Tangerine
        GoogleColor("7", 0xFF039BE5.toInt()), // Peacock
        GoogleColor("8", 0xFF616161.toInt()), // Graphite
        GoogleColor("9", 0xFF3F51B5.toInt()), // Blueberry
        GoogleColor("10", 0xFF0B8043.toInt()), // Basil
        GoogleColor("11", 0xFFD50000.toInt())  // Tomato
    )

    private fun findClosestGoogleColor(color: Int): GoogleColor {
        val r = (color shr 16) and 0xFF
        val g = (color shr 8) and 0xFF
        val b = color and 0xFF

        var closest = GOOGLE_CALENDAR_PALETTE[0]
        var minDistance = Long.MAX_VALUE

        for (palette in GOOGLE_CALENDAR_PALETTE) {
            val pr = (palette.color shr 16) and 0xFF
            val pg = (palette.color shr 8) and 0xFF
            val pb = palette.color and 0xFF

            val dr = (r - pr).toLong()
            val dg = (g - pg).toLong()
            val db = (b - pb).toLong()
            val distance = dr * dr + dg * dg + db * db

            if (distance < minDistance) {
                minDistance = distance
                closest = palette
            }
        }
        return closest
    }

    private fun setCalendarEventColor(eventId: String, color: Int): Boolean {
        return try {
            val cleanEventId = eventId.substringBefore(':').substringBefore('@')
            var accountName: String? = null
            var accountType: String? = null
            var calendarId: String? = null

            // 1. Look up calendarId, accountName, and accountType for this event
            contentResolver.query(
                CalendarContract.Events.CONTENT_URI,
                arrayOf(CalendarContract.Events.CALENDAR_ID),
                "${CalendarContract.Events._ID} = ?",
                arrayOf(cleanEventId),
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    calendarId = cursor.getString(0)
                }
            }

            if (calendarId != null) {
                contentResolver.query(
                    CalendarContract.Calendars.CONTENT_URI,
                    arrayOf(CalendarContract.Calendars.ACCOUNT_NAME, CalendarContract.Calendars.ACCOUNT_TYPE),
                    "${CalendarContract.Calendars._ID} = ?",
                    arrayOf(calendarId),
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        accountName = cursor.getString(0)
                        accountType = cursor.getString(1)
                    }
                }
            }

            // 2. Query available EVENT colors from CalendarContract.Colors table for this account
            var bestColorKey: String? = null
            var bestColorVal: Int? = null
            var minDistance = Long.MAX_VALUE

            val r = (color shr 16) and 0xFF
            val g = (color shr 8) and 0xFF
            val b = color and 0xFF

            try {
                val colorsProjection = arrayOf(
                    CalendarContract.Colors.COLOR_KEY,
                    CalendarContract.Colors.COLOR
                )
                val colorsSelection: String
                val colorsArgs: Array<String>
                if (!accountName.isNullOrEmpty() && !accountType.isNullOrEmpty()) {
                    colorsSelection = "${CalendarContract.Colors.COLOR_TYPE} = ? AND ${CalendarContract.Colors.ACCOUNT_NAME} = ? AND ${CalendarContract.Colors.ACCOUNT_TYPE} = ?"
                    colorsArgs = arrayOf(CalendarContract.Colors.TYPE_EVENT.toString(), accountName!!, accountType!!)
                } else {
                    colorsSelection = "${CalendarContract.Colors.COLOR_TYPE} = ?"
                    colorsArgs = arrayOf(CalendarContract.Colors.TYPE_EVENT.toString())
                }

                contentResolver.query(
                    CalendarContract.Colors.CONTENT_URI,
                    colorsProjection,
                    colorsSelection,
                    colorsArgs,
                    null
                )?.use { cursor ->
                    while (cursor.moveToNext()) {
                        val cKey = cursor.getString(0)
                        val cVal = cursor.getInt(1)

                        val cr = (cVal shr 16) and 0xFF
                        val cg = (cVal shr 8) and 0xFF
                        val cb = cVal and 0xFF

                        val dr = (r - cr).toLong()
                        val dg = (g - cg).toLong()
                        val db = (b - cb).toLong()
                        val distance = dr * dr + dg * dg + db * db

                        if (distance < minDistance) {
                            minDistance = distance
                            bestColorKey = cKey
                            bestColorVal = cVal
                        }
                    }
                }
            } catch (ce: Exception) {
                ce.printStackTrace()
            }

            // Fallback to Google Palette if Colors table is empty or inaccessible
            if (bestColorKey == null) {
                val closest = findClosestGoogleColor(color)
                bestColorKey = closest.key
                bestColorVal = closest.color
            }

            // 3. Step A: Update EVENT_COLOR_KEY only (sanctioned Android path for non-sync-adapters)
            // Android's CalendarProvider automatically resolves EVENT_COLOR from the key and marks DIRTY=1.
            var updated = false
            try {
                val values = ContentValues().apply {
                    put(CalendarContract.Events.EVENT_COLOR_KEY, bestColorKey)
                }
                val rows = contentResolver.update(
                    CalendarContract.Events.CONTENT_URI,
                    values,
                    "${CalendarContract.Events._ID} = ?",
                    arrayOf(cleanEventId)
                )
                updated = rows > 0
                android.util.Log.d(
                    "AttendMateCalendar",
                    "setCalendarEventColor event=$cleanEventId account=$accountName/$accountType argb=0x${Integer.toHexString(color)} -> key=$bestColorKey rows=$rows"
                )
            } catch (e: Exception) {
                android.util.Log.w("AttendMateCalendar", "setCalendarEventColor key update failed: ${e.message}")
            }

            // 4. Step B: Only apply CALLER_IS_SYNCADAPTER fallback for local offline calendars.
            // Never set DIRTY=1 manually on synced cloud accounts (e.g. Google Calendar).
            if (!updated && accountName != null && accountType == CalendarContract.ACCOUNT_TYPE_LOCAL) {
                try {
                    val syncUri = CalendarContract.Events.CONTENT_URI.buildUpon()
                        .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
                        .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, accountName)
                        .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, accountType)
                        .build()

                    val syncValues = ContentValues().apply {
                        if (bestColorVal != null) {
                            put(CalendarContract.Events.EVENT_COLOR, bestColorVal)
                        }
                        put(CalendarContract.Events.EVENT_COLOR_KEY, bestColorKey)
                    }
                    val rows = contentResolver.update(
                        syncUri,
                        syncValues,
                        "${CalendarContract.Events._ID} = ?",
                        arrayOf(cleanEventId)
                    )
                    updated = rows > 0
                } catch (e: Exception) {
                    e.printStackTrace()
                }
            }

            updated
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }

    /**
     * Updates an existing calendar event in place without triggering Android's
     * "Cannot have both DTEND and DURATION in an event" error on recurring series.
     */
    private fun updateCalendarEvent(
        eventId: String,
        title: String,
        description: String?,
        location: String?,
        startMillis: Long,
        endMillis: Long,
        isRecurring: Boolean
    ): Boolean {
        return try {
            val cleanEventId = eventId.substringBefore(':').substringBefore('@')
            val idLong = cleanEventId.toLongOrNull() ?: return false
            val values = ContentValues().apply {
                put(CalendarContract.Events.TITLE, title)
                if (description != null) {
                    put(CalendarContract.Events.DESCRIPTION, description)
                } else {
                    putNull(CalendarContract.Events.DESCRIPTION)
                }
                if (location != null) {
                    put(CalendarContract.Events.EVENT_LOCATION, location)
                } else {
                    putNull(CalendarContract.Events.EVENT_LOCATION)
                }
                put(CalendarContract.Events.DTSTART, startMillis)
                if (isRecurring) {
                    val durationSeconds = ((endMillis - startMillis) / 1000L).coerceAtLeast(60L)
                    put(CalendarContract.Events.DURATION, "PT${durationSeconds}S")
                    putNull(CalendarContract.Events.DTEND)
                } else {
                    put(CalendarContract.Events.DTEND, endMillis)
                    putNull(CalendarContract.Events.DURATION)
                }
            }
            val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, idLong)
            val rows = contentResolver.update(uri, values, null, null)
            android.util.Log.d(
                "AttendMateCalendar",
                "updateCalendarEvent event=$cleanEventId recurring=$isRecurring rows=$rows"
            )
            rows > 0
        } catch (e: Exception) {
            android.util.Log.w("AttendMateCalendar", "updateCalendarEvent failed for $eventId: ${e.message}")
            false
        }
    }

    /**
     * Declaratively synchronizes cancelled occurrence exceptions for a recurring event
     * using Android's official CONTENT_EXCEPTION_URI + STATUS_CANCELED mechanism.
     *
     * - Unmarked dates (existing STATUS_CANCELED exception rows not in [excludedTimestamps])
     *   are deleted so the class reappears on the calendar.
     * - Newly marked dates (holiday / absent / plannedAbsent) get a STATUS_CANCELED
     *   exception row so both local CalendarProvider and Google Calendar hide that instance.
     * - Clears any stale EXDATE value and rewrites DTSTART/DURATION so Android invalidates
     *   the Instances cache immediately.
     */
    private fun syncCalendarEventExceptions(
        eventId: String,
        excludedTimestamps: List<Long>
    ): Boolean {
        return try {
            val masterIdLong = eventId.toLongOrNull() ?: return false
            var calendarId: String? = null
            var dtstart: Long? = null
            var duration: String? = null
            var rrule: String? = null
            var existingExdate: String? = null

            contentResolver.query(
                CalendarContract.Events.CONTENT_URI,
                arrayOf(
                    CalendarContract.Events.CALENDAR_ID,
                    CalendarContract.Events.DTSTART,
                    CalendarContract.Events.DURATION,
                    CalendarContract.Events.RRULE,
                    CalendarContract.Events.EXDATE
                ),
                "${CalendarContract.Events._ID} = ? AND ${CalendarContract.Events.DELETED} = 0",
                arrayOf(eventId),
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    calendarId = cursor.getString(0)
                    dtstart = if (cursor.isNull(1)) null else cursor.getLong(1)
                    duration = cursor.getString(2)
                    rrule = cursor.getString(3)
                    existingExdate = cursor.getString(4)
                }
            }

            if (calendarId == null || rrule == null) {
                return false
            }

            var accountName: String? = null
            var accountType: String? = null
            contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                arrayOf(CalendarContract.Calendars.ACCOUNT_NAME, CalendarContract.Calendars.ACCOUNT_TYPE),
                "${CalendarContract.Calendars._ID} = ?",
                arrayOf(calendarId),
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    accountName = cursor.getString(0)
                    accountType = cursor.getString(1)
                }
            }

            // 1. Read existing non-deleted cancellation exception rows for this master event
            val existingByMinute = mutableMapOf<Long, Long>() // originalInstanceMinute -> exceptionEventId
            contentResolver.query(
                CalendarContract.Events.CONTENT_URI,
                arrayOf(
                    CalendarContract.Events._ID,
                    CalendarContract.Events.ORIGINAL_INSTANCE_TIME,
                    CalendarContract.Events.STATUS
                ),
                "${CalendarContract.Events.ORIGINAL_ID} = ? AND ${CalendarContract.Events.DELETED} = 0 AND ${CalendarContract.Events.STATUS} = ?",
                arrayOf(eventId, CalendarContract.Events.STATUS_CANCELED.toString()),
                null
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndex(CalendarContract.Events._ID)
                val tsIdx = cursor.getColumnIndex(CalendarContract.Events.ORIGINAL_INSTANCE_TIME)
                while (cursor.moveToNext()) {
                    if (!cursor.isNull(tsIdx)) {
                        val exId = cursor.getLong(idIdx)
                        val exTs = cursor.getLong(tsIdx)
                        existingByMinute[exTs / 60_000L] = exId
                    }
                }
            }

            val desiredByMinute = excludedTimestamps.associateBy { it / 60_000L }
            var changed = false

            // 2. Remove stale cancellation exceptions for dates that are no longer excluded
            for ((minuteKey, exId) in existingByMinute) {
                if (!desiredByMinute.containsKey(minuteKey)) {
                    val uri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, exId)
                    val deleted = contentResolver.delete(uri, null, null)
                    if (deleted > 0) changed = true
                }
            }

            // 3. Insert cancellation exceptions for newly excluded dates
            // Use the standard (non-sync-adapter) CONTENT_EXCEPTION_URI first so Android sets DIRTY=1
            // and Google Calendar's sync adapter propagates the cancellation to the cloud.
            val baseExceptionUri = CalendarContract.Events.CONTENT_EXCEPTION_URI
                .buildUpon()
                .appendPath(eventId)
                .build()

            for ((minuteKey, ts) in desiredByMinute) {
                if (existingByMinute.containsKey(minuteKey)) continue

                val values = ContentValues().apply {
                    put(CalendarContract.Events.ORIGINAL_INSTANCE_TIME, ts)
                    put(CalendarContract.Events.STATUS, CalendarContract.Events.STATUS_CANCELED)
                }

                var insertedUri: Uri? = null
                try {
                    insertedUri = contentResolver.insert(baseExceptionUri, values)
                } catch (_: Exception) {
                    insertedUri = null
                }

                // Fallback for local/OEM calendars that require sync-adapter parameters
                if (insertedUri == null && accountName != null && accountType != null) {
                    try {
                        val syncExUri = CalendarContract.Events.CONTENT_EXCEPTION_URI.buildUpon()
                            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
                            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, accountName)
                            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, accountType)
                            .appendPath(eventId)
                            .build()
                        insertedUri = contentResolver.insert(syncExUri, values)
                    } catch (e: Exception) {
                        e.printStackTrace()
                    }
                }

                if (insertedUri != null) {
                    changed = true
                }
            }

            // 4. Clear any legacy EXDATE and touch DTSTART/DURATION so CalendarProvider
            // invalidates its Instances expansion cache immediately.
            if (!existingExdate.isNullOrEmpty() || changed) {
                try {
                    val masterUri = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, masterIdLong)
                    val touchValues = ContentValues().apply {
                        if (!existingExdate.isNullOrEmpty()) {
                            putNull(CalendarContract.Events.EXDATE)
                        }
                        if (dtstart != null) {
                            put(CalendarContract.Events.DTSTART, dtstart)
                        }
                        if (duration != null) {
                            put(CalendarContract.Events.DURATION, duration)
                        }
                    }
                    if (touchValues.size() > 0) {
                        contentResolver.update(masterUri, touchValues, null, null)
                    }
                } catch (e: Exception) {
                    e.printStackTrace()
                }
            }

            true
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }

    private fun triggerCalendarSync(calendarId: String? = null) {
        try {
            val accountsToSync = mutableSetOf<android.accounts.Account>()
            if (calendarId != null && calendarId.isNotEmpty()) {
                contentResolver.query(
                    CalendarContract.Calendars.CONTENT_URI,
                    arrayOf(CalendarContract.Calendars.ACCOUNT_NAME, CalendarContract.Calendars.ACCOUNT_TYPE),
                    "${CalendarContract.Calendars._ID} = ?",
                    arrayOf(calendarId),
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val name = cursor.getString(0)
                        val type = cursor.getString(1)
                        if (!name.isNullOrEmpty() && !type.isNullOrEmpty() && type != CalendarContract.ACCOUNT_TYPE_LOCAL) {
                            accountsToSync.add(android.accounts.Account(name, type))
                        }
                    }
                }
            } else {
                contentResolver.query(
                    CalendarContract.Calendars.CONTENT_URI,
                    arrayOf(CalendarContract.Calendars.ACCOUNT_NAME, CalendarContract.Calendars.ACCOUNT_TYPE),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    while (cursor.moveToNext()) {
                        val name = cursor.getString(0)
                        val type = cursor.getString(1)
                        if (!name.isNullOrEmpty() && !type.isNullOrEmpty() && type != CalendarContract.ACCOUNT_TYPE_LOCAL) {
                            accountsToSync.add(android.accounts.Account(name, type))
                        }
                    }
                }
            }

            for (account in accountsToSync) {
                val bundle = Bundle().apply {
                    putBoolean(ContentResolver.SYNC_EXTRAS_MANUAL, true)
                    putBoolean(ContentResolver.SYNC_EXTRAS_EXPEDITED, true)
                }
                ContentResolver.requestSync(account, CalendarContract.AUTHORITY, bundle)
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }
}
