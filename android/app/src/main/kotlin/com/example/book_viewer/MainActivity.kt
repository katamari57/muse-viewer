package com.example.book_viewer

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodCall
import jcifs.SmbConstants
import jcifs.config.PropertyConfiguration
import jcifs.context.BaseContext
import jcifs.smb.NtlmPasswordAuthenticator
import jcifs.smb.SmbFile
import jcifs.smb.SmbRandomAccessFile
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.io.InterruptedIOException
import java.util.Properties
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.withLock

class MainActivity : FlutterActivity() {
    private val worker = Executors.newFixedThreadPool(2)
    private val bookWorker = Executors.newFixedThreadPool(2)
    private val coverJobs = ConcurrentHashMap<String, AtomicBoolean>()
    private val books = ConcurrentHashMap<String, RangeBook>()
    private val smbCredentials by lazy { SmbCredentials(this) }
    private var picker: MethodChannel.Result? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "shelf/book")
            .setMethodCallHandler(::handleBook)
        MethodChannel(engine.dartExecutor.binaryMessenger, "shelf/credentials")
            .setMethodCallHandler(::handleCredentials)
        MethodChannel(engine.dartExecutor.binaryMessenger, "shelf/reader").setMethodCallHandler { call, result ->
            if (call.method == "setVisible" && call.arguments is Boolean) {
                setSystemBarsVisible(call.arguments as Boolean)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "shelf/storage").setMethodCallHandler { call, result ->
            if (call.method == "cancelCover") {
                coverJobs[call.arguments as String]?.set(true)
                result.success(null)
            } else if (call.method == "pick") {
                if (picker != null) { result.error("busy", "フォルダーを選択中です", null); return@setMethodCallHandler }
                picker = result
                startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION), 81)
            } else {
                val jobId = call.argument<String>("thumbnailJob")
                val canceled = jobId?.let { AtomicBoolean().also { flag -> coverJobs[it] = flag } }
                worker.execute {
                try {
                    val id = call.argument<String>("id")!!
                    val maxBytes = call.argument<Int>("maxBytes")
                    val includeModified = call.argument<Boolean>("includeModified") == true
                    checkCopyCanceled(canceled)
                    val value: Any = if (id.startsWith("smb://")) {
                        val base = smbContext()
                        try {
                            val auth = NtlmPasswordAuthenticator("", call.argument<String>("user") ?: "", call.argument<String>("password") ?: "")
                            SmbFile(id, base.withCredentials(auth)).use { file ->
                                val serverRoot = Uri.parse(id).path == "/"
                                if (call.method == "list") file.listFiles().mapNotNull { child ->
                                    child.use {
                                        val name = it.name.trimEnd('/')
                                        if (serverRoot && (name.endsWith('$') || it.type != SmbConstants.TYPE_SHARE)) null
                                        else mapOf(
                                            "name" to name, "id" to it.path,
                                            "dir" to (serverRoot || it.isDirectory),
                                            "modified" to if (includeModified && !serverRoot)
                                                runCatching { it.lastModified() }.getOrDefault(0L) else 0L
                                        )
                                    }
                                } else file.inputStream.use { cache(it, maxBytes, canceled) }
                            }
                        } finally { base.close() }
                    } else {
                        val tree = Uri.parse(id)
                        if (call.method == "list") {
                            val docId = if (Docs.isDocumentUri(this, tree)) Docs.getDocumentId(tree) else Docs.getTreeDocumentId(tree)
                            val children = Docs.buildChildDocumentsUriUsingTree(tree, docId)
                            val rows = mutableListOf<Map<String, Any>>()
                            val columns = arrayOf(Doc.COLUMN_DOCUMENT_ID, Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE, Doc.COLUMN_LAST_MODIFIED)
                            val cursor = contentResolver.query(children, columns, null, null, null)
                                ?: error("フォルダーを開けません")
                            cursor.use {
                                val modifiedColumn = it.getColumnIndex(Doc.COLUMN_LAST_MODIFIED)
                                while (it.moveToNext()) rows.add(mapOf(
                                    "id" to Docs.buildDocumentUriUsingTree(tree, it.getString(0)).toString(),
                                    "name" to it.getString(1), "dir" to (it.getString(2) == Doc.MIME_TYPE_DIR),
                                    "modified" to if (modifiedColumn >= 0 && !it.isNull(modifiedColumn))
                                        it.getLong(modifiedColumn) else 0L
                                ))
                            }
                            rows
                        } else contentResolver.openInputStream(tree)!!.use { cache(it, maxBytes, canceled) }
                    }
                    runOnUiThread { result.success(value) }
                } catch (e: Exception) {
                    runOnUiThread { result.error("storage", e.localizedMessage ?: "読み込みに失敗しました", null) }
                } finally {
                    if (jobId != null) coverJobs.remove(jobId)
                }
                }
            }
        }
    }

    private fun smbContext() = BaseContext(PropertyConfiguration(Properties().apply {
        setProperty("jcifs.smb.client.minVersion", "SMB202")
        setProperty("jcifs.smb.client.maxVersion", "SMB311")
        setProperty("jcifs.smb.client.connTimeout", "8000")
        setProperty("jcifs.smb.client.responseTimeout", "15000")
    }))

    private fun handleCredentials(call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
            try {
                val host = requireNotNull(call.argument<String>("host"))
                when (call.method) {
                    "load" -> result.success(smbCredentials.load(host))
                    "save" -> {
                        smbCredentials.save(
                            host,
                            requireNotNull(call.argument<String>("user")),
                            requireNotNull(call.argument<String>("password"))
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("credentials", "SMB認証情報にアクセスできませんでした", null)
            }
        }
    }

    private fun handleBook(call: MethodCall, result: MethodChannel.Result) {
        val job = requireNotNull(call.argument<String>("job"))
        if (call.method == "close") {
            books.remove(job)?.let { book ->
                book.canceled.set(true)
                bookWorker.execute {
                    if (book.lock.tryLock()) {
                        try { runCatching { book.close() } } finally { book.lock.unlock() }
                    }
                }
            }
            result.success(null)
            return
        }
        val book = if (call.method == "open") RangeBook().also { books[job] = it } else books[job]
        if (book == null) {
            result.error("closed", "読み込みを中止しました", null)
            return
        }
        bookWorker.execute {
            try {
                val value = book.lock.withLock {
                    book.checkActive()
                    when (call.method) {
                        "open" -> {
                            attachBookSource(book, call)
                            book.open(call.argument<Boolean>("pdf") == true)
                        }
                        "page" -> book.readPage(requireNotNull(call.argument<Int>("index")))
                        "range" -> {
                            val offset = requireNotNull(call.argument<Number>("offset")).toLong()
                            book.readRange(offset, requireNotNull(call.argument<Int>("size")))
                        }
                        else -> error("不明な読み込み操作です")
                    }
                }
                result.success(value)
            } catch (e: Exception) {
                if (call.method == "open") {
                    books.remove(job, book)
                    book.lock.withLock { runCatching { book.close() } }
                }
                result.error("book", e.localizedMessage ?: "本を読み込めませんでした", null)
            } finally {
                if (book.canceled.get()) {
                    book.lock.withLock { runCatching { book.close() } }
                }
            }
        }
    }

    private fun attachBookSource(book: RangeBook, call: MethodCall) {
        val id = requireNotNull(call.argument<String>("id"))
        if (id.startsWith("smb://")) {
            val base = smbContext()
            try {
                val auth = NtlmPasswordAuthenticator(
                    "", call.argument<String>("user") ?: "", call.argument<String>("password") ?: ""
                )
                val file = SmbFile(id, base.withCredentials(auth))
                try {
                    val handle = SmbRandomAccessFile(file, "r")
                    try {
                        book.channel = SmbReadChannel(handle, {
                            try { file.close() } finally { base.close() }
                        }, book::checkActive)
                    } catch (e: Exception) {
                        handle.close()
                        throw e
                    }
                } catch (e: Exception) {
                    file.close()
                    throw e
                }
            } catch (e: Exception) {
                base.close()
                throw e
            }
        } else {
            val uri = Uri.parse(id)
            val descriptor = requireNotNull(contentResolver.openFileDescriptor(uri, "r"))
            if (descriptor.statSize >= 0) {
                book.channel = ParcelFileDescriptor.AutoCloseInputStream(descriptor).channel
            } else {
                val path = ParcelFileDescriptor.AutoCloseInputStream(descriptor).use {
                    cache(it, null, book.canceled)
                }
                val file = File(path)
                book.temporaryFile = file
                book.channel = FileInputStream(file).channel
            }
        }
    }
    @Suppress("DEPRECATION")
    private fun setSystemBarsVisible(visible: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.apply {
                systemBarsBehavior = if (visible) WindowInsetsController.BEHAVIOR_DEFAULT
                    else WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                if (visible) show(WindowInsets.Type.systemBars()) else hide(WindowInsets.Type.systemBars())
            }
        } else {
            val flags = View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            val decor = window.decorView
            decor.systemUiVisibility = if (visible) decor.systemUiVisibility and flags.inv()
                else decor.systemUiVisibility or flags
        }
    }
    private fun checkCopyCanceled(canceled: AtomicBoolean?) {
        if (canceled?.get() == true) throw InterruptedIOException("サムネイル取得を中止しました")
    }

    private fun cache(input: InputStream, maxBytes: Int?, canceled: AtomicBoolean?): String {
        val file = File.createTempFile("reader-", ".book", cacheDir)
        try {
            file.outputStream().use { output ->
                if (maxBytes == null && canceled == null) {
                    input.copyTo(output)
                } else {
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    var total = 0
                    while (true) {
                        checkCopyCanceled(canceled)
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (maxBytes != null) {
                            total += count
                            require(total <= maxBytes) { "サムネイル取得のサイズ上限を超えました" }
                        }
                        output.write(buffer, 0, count)
                    }
                }
            }
            return file.absolutePath
        }
        catch (e: Exception) { file.delete(); throw e }
    }
    @Deprecated("Activity result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 81) return
        val reply = picker ?: return
        picker = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) { reply.success(null); return }
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            reply.success(uri.toString())
        } catch (e: Exception) { reply.error("permission", e.localizedMessage, null) }
    }
}
