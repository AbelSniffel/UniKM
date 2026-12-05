package com.example.unikm

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar

/** Persist all calendar reminders, but keep only the next OS alarm armed. */
class DeadlineReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == FIRE) deliverDue(context)
        scheduleNext(context)
    }

    companion object {
        private const val FIRE = "com.example.unikm.DEADLINE_REMINDER"
        private const val PREFS = "unikm_deadline_reminders"
        private const val QUEUE = "calendar_schedule_v1"
        private const val CHANNEL = "unikm_deadlines"

        fun replace(context: Context, records: List<Map<String, Any?>>) {
            val queue = JSONArray()
            records.forEach { queue.put(JSONObject(it)) }
            store(context, queue)
            scheduleNext(context)
        }

        private fun load(context: Context): JSONArray = try {
            JSONArray(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(QUEUE, "[]"))
        } catch (_: Exception) { JSONArray() }

        private fun store(context: Context, queue: JSONArray) {
            // Commit before returning from a broadcast: the process may be killed.
            check(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString(QUEUE, queue.toString()).commit())
        }

        private fun time(record: JSONObject): Long {
            val parts = record.getString("date").split('-').map { it.toInt() }
            return Calendar.getInstance().apply {
                clear()
                set(parts[0], parts[1] - 1, parts[2], 9, 0, 0)
            }.timeInMillis
        }

        private fun today(): Long = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }.timeInMillis

        private fun alarmIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
            context, 0, Intent(context, DeadlineReminderReceiver::class.java).setAction(FIRE),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        private fun scheduleNext(context: Context) {
            val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pending = alarmIntent(context)
            manager.cancel(pending)
            val queue = load(context)
            val valid = JSONArray()
            var next = Long.MAX_VALUE
            val midnight = today()
            for (i in 0 until queue.length()) {
                val record = queue.getJSONObject(i)
                val instant = time(record)
                if (instant >= midnight) {
                    valid.put(record)
                    next = minOf(next, instant)
                }
            }
            store(context, valid)
            if (next == Long.MAX_VALUE) return
            // Inexact alarms avoid requiring special exact-alarm permission.
            manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP,
                maxOf(next, System.currentTimeMillis() + 1000), pending)
        }

        private fun deliverDue(context: Context) {
            val queue = load(context)
            val remaining = JSONArray()
            val now = System.currentTimeMillis()
            val midnight = today()
            for (i in 0 until queue.length()) {
                val record = queue.getJSONObject(i)
                val instant = time(record)
                if (instant > now) remaining.put(record)
                else if (instant >= midnight) show(context, record)
            }
            store(context, remaining)
        }

        private fun show(context: Context, record: JSONObject) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, "Deadline Alerts", NotificationManager.IMPORTANCE_HIGH))
            }
            val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(context, CHANNEL)
                else @Suppress("DEPRECATION") Notification.Builder(context)
            val notification = builder.setSmallIcon(android.R.drawable.ic_popup_reminder)
                .setContentTitle(record.getString("title"))
                .setContentText(record.getString("body"))
                .setStyle(Notification.BigTextStyle().bigText(record.getString("body")))
                .setContentIntent(open).setAutoCancel(true).build()
            try { manager.notify(record.getInt("id"), notification) }
            catch (_: SecurityException) { /* Notification permission was revoked. */ }
        }
    }
}
