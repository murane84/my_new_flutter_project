package com.ozilane.aluta

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.LoadParams
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

/**
 * "Scan receipt" and statement PDFs in the Wallet Diary (channel aluta/receipts).
 *
 * Read on this phone, offline: Google's on-device text recognition (the
 * Latin model is bundled, so no download and no Google Play services
 * needed) and Android's own PDF renderer. Only the words and their boxes go
 * back to Dart (lib/services/receipt_reader_io.dart), which rebuilds the
 * lines; the file is never uploaded or kept.
 *
 *  image {path}           -> {"words":[{s,x,y,w,h}]}           pixels, y down
 *  pdf   {path, password} -> {"pages":[{h, words:[...]}]}      points, y down
 *                            or {"error":"password"} / {"error":"password-unsupported"}
 *                            (Android before 15 can't open password-protected PDFs)
 */
object ReceiptReader {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val recognizer by lazy { TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS) }

    fun register(engine: FlutterEngine, context: Context) {
        val app = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, "aluta/receipts")
            .setMethodCallHandler { call, result ->
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("args", "No file", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "image" -> work(result) { image(app, path) }
                    "pdf" -> work(result) { pdf(path, call.argument<String>("password") ?: "") }
                    else -> result.notImplemented()
                }
            }
    }

    // Off the main thread; the answer goes back on it.
    private fun work(result: MethodChannel.Result, job: () -> String) {
        worker.execute {
            val out = try {
                job()
            } catch (e: Throwable) {
                JSONObject().put("error", e.message ?: e.toString()).toString()
            }
            main.post { result.success(out) }
        }
    }

    private fun words(img: InputImage, div: Float): JSONArray {
        val text = Tasks.await(recognizer.process(img))
        val out = JSONArray()
        for (block in text.textBlocks) {
            for (line in block.lines) {
                for (el in line.elements) {
                    val b = el.boundingBox ?: continue
                    out.put(
                        JSONObject()
                            .put("s", el.text)
                            .put("x", (b.left / div).toDouble())
                            .put("y", (b.top / div).toDouble())
                            .put("w", (b.width() / div).toDouble())
                            .put("h", (b.height() / div).toDouble())
                    )
                }
            }
        }
        return out
    }

    private fun image(context: Context, path: String): String {
        // fromFilePath turns the photo upright (EXIF), so the boxes are too.
        val img = InputImage.fromFilePath(context, Uri.fromFile(File(path)))
        return JSONObject().put("words", words(img, 1f)).toString()
    }

    private fun pdf(path: String, password: String): String {
        val fd = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = try {
            if (password.isNotEmpty() && Build.VERSION.SDK_INT >= 35) {
                PdfRenderer(fd, LoadParams.Builder().setPassword(password).build())
            } else {
                PdfRenderer(fd)
            }
        } catch (e: SecurityException) {
            fd.close()
            val err = if (Build.VERSION.SDK_INT >= 35) "password" else "password-unsupported"
            return JSONObject().put("error", err).toString()
        }
        renderer.use { r ->
            val pages = JSONArray()
            for (i in 0 until minOf(r.pageCount, 60)) {
                r.openPage(i).use { page ->
                    // Page size is in points; draw at 3x (216 dpi), at most
                    // 4096 px on the long side.
                    val longest = maxOf(page.width, page.height).toFloat()
                    val k = minOf(3f, 4096f / longest)
                    val bmp = Bitmap.createBitmap(
                        (page.width * k).toInt(), (page.height * k).toInt(), Bitmap.Config.ARGB_8888
                    )
                    bmp.eraseColor(Color.WHITE)
                    page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val ws = words(InputImage.fromBitmap(bmp, 0), k)
                    bmp.recycle()
                    pages.put(JSONObject().put("h", page.height.toDouble()).put("words", ws))
                }
            }
            return JSONObject().put("pages", pages).toString()
        }
    }
}
