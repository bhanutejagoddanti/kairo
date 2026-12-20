package com.kairo.smart_todo

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.app.Notification
import org.json.JSONObject

/**
 * Local notifications without a plugin and without a background service:
 * AlarmManager fires [AlarmReceiver], which posts the notification.
 * Pending alarms are mirrored in SharedPreferences so [BootReceiver] can
 * restore them after a reboot (alarms do not survive reboots).
 */
object Notifier {
    private const val CHANNEL = "kairo_reminders"
    private const val STORE = "kairo_alarms"

    fun enabled(ctx: Context): Boolean =
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).areNotificationsEnabled()

    fun canExact(ctx: Context): Boolean {
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms()
    }

    private fun ensureChannel(ctx: Context) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Task reminders", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "Deadlines, scheduled task starts and daily summaries"
                }
            )
        }
    }

    private fun alarmIntent(ctx: Context, id: Int, title: String, body: String, taskId: String?): PendingIntent {
        val i = Intent(ctx, AlarmReceiver::class.java).apply {
            action = "com.kairo.smart_todo.ALARM.$id"
            putExtra("id", id)
            putExtra("title", title)
            putExtra("body", body)
            putExtra(AlarmReceiver.EXTRA_TASK_ID, taskId)
        }
        return PendingIntent.getBroadcast(ctx, id, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun schedule(ctx: Context, id: Int, atMillis: Long, title: String, body: String, taskId: String?, persist: Boolean = true) {
        if (atMillis <= System.currentTimeMillis()) return
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val pi = alarmIntent(ctx, id, title, body, taskId)
        // Exact when the user allowed it; otherwise an inexact doze-friendly alarm.
        if (canExact(ctx)) {
            am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMillis, pi)
        } else {
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMillis, pi)
        }
        if (persist) {
            val o = JSONObject().put("at", atMillis).put("title", title).put("body", body).put("taskId", taskId ?: "")
            ctx.getSharedPreferences(STORE, Context.MODE_PRIVATE).edit().putString(id.toString(), o.toString()).apply()
        }
    }

    fun cancel(ctx: Context, id: Int) {
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        am.cancel(alarmIntent(ctx, id, "", "", null))
        ctx.getSharedPreferences(STORE, Context.MODE_PRIVATE).edit().remove(id.toString()).apply()
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(id)
    }

    fun restoreAll(ctx: Context) {
        val sp = ctx.getSharedPreferences(STORE, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val edit = sp.edit()
        for ((k, v) in sp.all) {
            try {
                val o = JSONObject(v as String)
                val at = o.getLong("at")
                if (at <= now) { edit.remove(k); continue }
                schedule(ctx, k.toInt(), at, o.getString("title"), o.getString("body"),
                    o.optString("taskId").ifEmpty { null }, persist = false)
            } catch (_: Exception) { edit.remove(k) }
        }
        edit.apply()
    }

    fun post(ctx: Context, id: Int, title: String, body: String, taskId: String?) {
        ensureChannel(ctx)
        val open = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(AlarmReceiver.EXTRA_TASK_ID, taskId)
        }
        val content = PendingIntent.getActivity(ctx, id, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_kairo)
            .setColor(0xFF5B5BD6.toInt())
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(content)
            .setCategory(Notification.CATEGORY_REMINDER)
            .build()
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(id, n)
        ctx.getSharedPreferences(STORE, Context.MODE_PRIVATE).edit().remove(id.toString()).apply()
    }
}

class AlarmReceiver : BroadcastReceiver() {
    companion object { const val EXTRA_TASK_ID = "kairo_task_id" }

    override fun onReceive(context: Context, intent: Intent) {
        Notifier.post(
            context,
            intent.getIntExtra("id", 0),
            intent.getStringExtra("title") ?: "Reminder",
            intent.getStringExtra("body") ?: "",
            intent.getStringExtra(EXTRA_TASK_ID),
        )
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val a = intent.action ?: return
        if (a == Intent.ACTION_BOOT_COMPLETED || a == Intent.ACTION_MY_PACKAGE_REPLACED ||
            a == "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED") {
            Notifier.restoreAll(context)
        }
    }
}
