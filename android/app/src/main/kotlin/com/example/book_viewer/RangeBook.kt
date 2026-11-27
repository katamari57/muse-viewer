package com.example.book_viewer

import jcifs.smb.SmbRandomAccessFile
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry
import org.apache.commons.compress.archivers.zip.ZipFile
import org.apache.commons.compress.archivers.zip.ZipMethod
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InterruptedIOException
import java.nio.ByteBuffer
import java.nio.channels.ClosedChannelException
import java.nio.channels.NonWritableChannelException
import java.nio.channels.SeekableByteChannel
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock

internal class RangeBook : AutoCloseable {
    val canceled = AtomicBoolean()
    val lock = ReentrantLock()
    var channel: SeekableByteChannel? = null
    var temporaryFile: File? = null
    private var zip: ZipFile? = null
    private var pages: List<ZipArchiveEntry> = emptyList()

    fun open(isPdf: Boolean): Map<String, Any> {
        checkActive()
        val source = checkNotNull(channel)
        if (isPdf) return mapOf("size" to source.size())
        val archive = ZipFile.builder()
            .setSeekableByteChannel(source)
            .setIgnoreLocalFileHeader(true)
            .get()
        zip = archive
        pages = archive.entries.asSequence().filter { !it.isDirectory }.toList()
        return mapOf("pages" to pages.map { it.name })
    }

    fun readRange(position: Long, size: Int): ByteArray {
        require(position >= 0 && size in 0..1024 * 1024)
        val source = checkNotNull(channel)
        val bytes = ByteBuffer.allocate(size)
        source.position(position)
        while (bytes.hasRemaining()) {
            checkActive()
            if (source.read(bytes) <= 0) break
        }
        return bytes.array().copyOf(bytes.position())
    }

    fun readPage(index: Int): ByteArray {
        checkActive()
        val entry = pages[index]
        val limit = 100 * 1024 * 1024
        require(entry.size in 0..limit.toLong()) { "画像サイズが大きすぎます" }
        val archive = checkNotNull(zip)
        val method = ZipMethod.getMethodByCode(entry.method)
        val optional = method == ZipMethod.ZSTD || method == ZipMethod.ZSTD_DEPRECATED ||
            method == ZipMethod.XZ
        require(!optional && archive.canReadEntryData(entry)) { "このZIPの圧縮方式には対応していません" }
        return archive.getInputStream(entry).use { input ->
            val output = ByteArrayOutputStream(minOf(entry.size.toInt(), 256 * 1024))
            val buffer = ByteArray(64 * 1024)
            while (true) {
                checkActive()
                val count = input.read(buffer)
                if (count < 0) break
                require(output.size() + count <= limit) { "画像サイズが大きすぎます" }
                output.write(buffer, 0, count)
            }
            output.toByteArray()
        }
    }

    fun checkActive() {
        if (canceled.get()) throw InterruptedIOException("読み込みを中止しました")
    }

    override fun close() {
        val archive = zip
        val source = channel
        zip = null
        channel = null
        pages = emptyList()
        try {
            if (archive != null) archive.close() else source?.close()
        } finally {
            temporaryFile?.delete()
            temporaryFile = null
        }
    }
}

internal class SmbReadChannel(
    private val file: SmbRandomAccessFile,
    private val release: () -> Unit,
    private val checkActive: () -> Unit
) : SeekableByteChannel {
    private val length = file.length()
    private val buffer = ByteArray(128 * 1024)
    private var bufferStart = -1L
    private var bufferCount = 0
    private var offset = 0L
    private var open = true

    override fun read(target: ByteBuffer): Int {
        if (!open) throw ClosedChannelException()
        checkActive()
        if (!target.hasRemaining()) return 0
        if (offset >= length) return -1
        if (offset < bufferStart || offset >= bufferStart + bufferCount) {
            bufferStart = (offset / buffer.size) * buffer.size
            bufferCount = 0
            file.seek(bufferStart)
            val amount = minOf(buffer.size.toLong(), length - bufferStart).toInt()
            while (bufferCount < amount) {
                checkActive()
                val read = file.read(buffer, bufferCount, amount - bufferCount)
                if (read <= 0) break
                bufferCount += read
            }
        }
        val start = (offset - bufferStart).toInt()
        if (start >= bufferCount) return -1
        val count = minOf(target.remaining(), bufferCount - start)
        target.put(buffer, start, count)
        offset += count
        return count
    }

    override fun position(): Long = offset
    override fun position(next: Long): SeekableByteChannel {
        require(next >= 0)
        offset = next
        return this
    }
    override fun size(): Long = length
    override fun isOpen(): Boolean = open
    override fun write(source: ByteBuffer): Int = throw NonWritableChannelException()
    override fun truncate(size: Long): SeekableByteChannel = throw NonWritableChannelException()
    override fun close() {
        if (!open) return
        open = false
        try { file.close() } finally { release() }
    }
}
