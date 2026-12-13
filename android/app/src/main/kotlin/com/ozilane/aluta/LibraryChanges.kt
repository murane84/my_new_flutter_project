package com.ozilane.aluta

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract
import android.provider.MediaStore
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * "Has anything changed since I last looked?" — answered by Android itself,
 * cheaply, so Ozily re-reads the phone's music library or address book only
 * when something really changed (library_changes.dart).
 *
 *  - mediaStamp: MediaStore's generation for each storage volume (Android
 *    11+): it moves whenever any media is added, changed or removed. No
 *    query at all. Null below Android 11.
 *  - contactsStamp: number of contacts + the newest "last updated" time +
 *    the newest deletion time. A new, edited (a number too) or deleted
 *    contact changes it. Null without the contacts permission.
 *
 * Both run off the main thread.
 */
object LibraryChanges {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine, context: Context) {
        val app = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, "aluta/library_changes")
            .setMethodCallHandler { call, result ->
                val job: ((Context) -> String?)? = when (call.method) {
                    "mediaStamp" -> ::mediaStamp
                    "contactsStamp" -> ::contactsStamp
                    else -> null
                }
                if (job == null) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                io.execute {
                    val v = try { job(app) } catch (e: Throwable) { null }
                    main.post { result.success(v) }
                }
            }
    }

    private fun mediaStamp(ctx: Context): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val vols = MediaStore.getExternalVolumeNames(ctx).sorted()
        if (vols.isEmpty()) return null
        return vols.joinToString(",") { "$it:${MediaStore.getGeneration(ctx, it)}" }
    }

    private fun contactsStamp(ctx: Context): String? {
        val cr = ctx.contentResolver
        var count = 0
        var last = 0L
        cr.query(
            ContactsContract.Contacts.CONTENT_URI,
            arrayOf(ContactsContract.Contacts.CONTACT_LAST_UPDATED_TIMESTAMP),
            null, null, null
        )?.use { c ->
            count = c.count
            val i = c.getColumnIndex(ContactsContract.Contacts.CONTACT_LAST_UPDATED_TIMESTAMP)
            if (i >= 0) {
                while (c.moveToNext()) {
                    val t = c.getLong(i)
                    if (t > last) last = t
                }
            }
        } ?: return null
        var deleted = 0L
        try {
            cr.query(
                ContactsContract.DeletedContacts.CONTENT_URI,
                arrayOf(ContactsContract.DeletedContacts.CONTACT_DELETED_TIMESTAMP),
                null, null,
                "${ContactsContract.DeletedContacts.CONTACT_DELETED_TIMESTAMP} DESC"
            )?.use { c -> if (c.moveToFirst()) deleted = c.getLong(0) }
        } catch (e: Throwable) { /* not on this phone: count + updates still tell */ }
        return "$count:$last:$deleted"
    }
}
