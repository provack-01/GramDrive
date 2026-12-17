package app.gramdrive.gramdrive

import android.database.Cursor
import android.database.MatrixCursor
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.HandlerThread
import android.os.ParcelFileDescriptor
import android.os.ProxyFileDescriptorCallback
import android.os.storage.StorageManager
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.EXTRA_ERROR
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import android.util.Base64
import android.webkit.MimeTypeMap
import org.json.JSONObject
import org.w3c.dom.Element
import java.io.File
import java.io.FileNotFoundException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Shows the GramDrive files in the phone's own Files app.
 *
 * It does not talk to Telegram. It asks the small server that GramDrive runs
 * on this phone (127.0.0.1, with its own password), so it works while
 * GramDrive is open or still in the background.
 */
class GramDriveProvider : DocumentsProvider() {

    private class Node(
        val path: String,
        val name: String,
        val isFolder: Boolean,
        val size: Long,
        val modified: Long,
    )

    private class Bridge(val port: Int, val token: String)

    // Files made by another app a moment ago, before they reach the drive.
    private val justCreated = HashMap<String, Long>()
    private val io: HandlerThread by lazy { HandlerThread("gramdrive-files").also { it.start() } }

    override fun onCreate(): Boolean = true

    // ---- Talking to the local server -------------------------------------

    private fun bridge(): Bridge? {
        val ctx = context ?: return null
        return try {
            val f = File(ctx.filesDir, "gd_bridge.json")
            if (!f.exists()) return null
            val j = JSONObject(f.readText())
            if (!j.optBoolean("enabled", true)) return null
            Bridge(j.getInt("port"), j.getString("token"))
        } catch (e: Exception) {
            null
        }
    }

    private fun urlFor(b: Bridge, path: String): URL {
        val encoded = path.split("/").filter { it.isNotEmpty() }
            .joinToString("/") { URLEncoder.encode(it, "UTF-8").replace("+", "%20") }
        return URL("http://127.0.0.1:${b.port}/$encoded")
    }

    private fun open(b: Bridge, path: String, method: String): HttpURLConnection {
        val c = urlFor(b, path).openConnection() as HttpURLConnection
        c.requestMethod = method
        val login = Base64.encodeToString("gramdrive:${b.token}".toByteArray(), Base64.NO_WRAP)
        c.setRequestProperty("Authorization", "Basic $login")
        c.connectTimeout = 4000
        c.readTimeout = 60000
        return c
    }

    private fun propfind(b: Bridge, path: String, depth: Int): List<Node> {
        val c = open(b, path, "PROPFIND")
        c.setRequestProperty("Depth", "$depth")
        c.setRequestProperty("Content-Type", "application/xml")
        c.doOutput = true
        c.outputStream.use {
            it.write(
                "<?xml version=\"1.0\"?><propfind xmlns=\"DAV:\"><allprop/></propfind>"
                    .toByteArray()
            )
        }
        if (c.responseCode == 404) throw FileNotFoundException(path)
        if (c.responseCode !in 200..299) throw FileNotFoundException("Server said ${c.responseCode}")
        val doc = c.inputStream.use {
            val f = DocumentBuilderFactory.newInstance()
            f.isNamespaceAware = true
            f.newDocumentBuilder().parse(it)
        }
        val out = ArrayList<Node>()
        val responses = doc.getElementsByTagNameNS("*", "response")
        val dateFormat = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss zzz", Locale.US)
        for (i in 0 until responses.length) {
            val r = responses.item(i) as Element
            fun text(tag: String): String? {
                val l = r.getElementsByTagNameNS("*", tag)
                return if (l.length > 0) l.item(0).textContent else null
            }
            val href = text("href") ?: continue
            val decoded = java.net.URLDecoder.decode(href.replace("+", "%2B"), "UTF-8")
            val clean = decoded.trim('/')
            val folder = r.getElementsByTagNameNS("*", "collection").length > 0
            val modified = try {
                text("getlastmodified")?.let { dateFormat.parse(it)?.time } ?: 0L
            } catch (e: Exception) {
                0L
            }
            out.add(
                Node(
                    path = clean,
                    name = clean.substringAfterLast('/'),
                    isFolder = folder,
                    size = text("getcontentlength")?.trim()?.toLongOrNull() ?: 0L,
                    modified = modified,
                )
            )
        }
        return out
    }

    // ---- Document ids are paths: "root" is the top, "root/a/b.jpg" a file ---

    private fun pathOf(id: String): String = id.removePrefix("root").trim('/')
    private fun idOf(path: String): String = if (path.isEmpty()) "root" else "root/$path"

    private fun mimeOf(node: Node): String {
        if (node.isFolder) return Document.MIME_TYPE_DIR
        val ext = node.name.substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
    }

    private fun addRow(c: MatrixCursor, node: Node) {
        val flags = if (node.isFolder)
            Document.FLAG_DIR_SUPPORTS_CREATE or Document.FLAG_SUPPORTS_DELETE or
                Document.FLAG_SUPPORTS_RENAME
        else
            Document.FLAG_SUPPORTS_WRITE or Document.FLAG_SUPPORTS_DELETE or
                Document.FLAG_SUPPORTS_RENAME
        c.newRow()
            .add(Document.COLUMN_DOCUMENT_ID, idOf(node.path))
            .add(Document.COLUMN_DISPLAY_NAME, if (node.path.isEmpty()) "GramDrive" else node.name)
            .add(Document.COLUMN_MIME_TYPE, mimeOf(node))
            .add(Document.COLUMN_SIZE, if (node.isFolder) null else node.size)
            .add(Document.COLUMN_LAST_MODIFIED, if (node.modified == 0L) null else node.modified)
            .add(Document.COLUMN_FLAGS, flags)
    }

    private val docColumns = arrayOf(
        Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
        Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED, Document.COLUMN_FLAGS,
    )

    private fun withError(c: MatrixCursor, message: String): Cursor {
        c.extras = Bundle().apply { putString(EXTRA_ERROR, message) }
        return c
    }

    private val closedMessage =
        "Open GramDrive on this phone first, then come back here."

    // ---- The provider ---------------------------------------------------------

    override fun queryRoots(projection: Array<String>?): Cursor {
        val c = MatrixCursor(
            projection ?: arrayOf(
                Root.COLUMN_ROOT_ID, Root.COLUMN_FLAGS, Root.COLUMN_TITLE, Root.COLUMN_SUMMARY,
                Root.COLUMN_DOCUMENT_ID, Root.COLUMN_ICON,
            )
        )
        val ctx = context ?: return c
        if (bridge() == null && !File(ctx.filesDir, "gd_bridge.json").exists()) {
            // Still shown, so people can find it and read why it is empty.
        }
        c.newRow()
            .add(Root.COLUMN_ROOT_ID, "gramdrive")
            .add(Root.COLUMN_FLAGS, Root.FLAG_SUPPORTS_CREATE or Root.FLAG_SUPPORTS_IS_CHILD)
            .add(Root.COLUMN_TITLE, "GramDrive")
            .add(Root.COLUMN_SUMMARY, "Your files in Telegram")
            .add(Root.COLUMN_DOCUMENT_ID, "root")
            .add(Root.COLUMN_ICON, R.mipmap.ic_launcher)
        return c
    }

    override fun isChildDocument(parentDocumentId: String, documentId: String): Boolean =
        documentId == parentDocumentId || documentId.startsWith("$parentDocumentId/")

    override fun queryDocument(documentId: String, projection: Array<String>?): Cursor {
        val c = MatrixCursor(projection ?: docColumns)
        val path = pathOf(documentId)
        if (path.isEmpty()) {
            addRow(c, Node("", "GramDrive", true, 0, 0))
            return c
        }
        justCreated[path]?.let {
            addRow(c, Node(path, path.substringAfterLast('/'), false, 0, it))
            return c
        }
        val b = bridge() ?: return withError(c, closedMessage)
        try {
            addRow(c, propfind(b, path, 0).first())
        } catch (e: FileNotFoundException) {
            throw e
        } catch (e: Exception) {
            return withError(c, closedMessage)
        }
        return c
    }

    override fun queryChildDocuments(
        parentDocumentId: String,
        projection: Array<String>?,
        sortOrder: String?,
    ): Cursor {
        val c = MatrixCursor(projection ?: docColumns)
        val b = bridge() ?: return withError(c, closedMessage)
        val parent = pathOf(parentDocumentId)
        try {
            for (n in propfind(b, parent, 1)) {
                if (n.path == parent) continue
                justCreated.remove(n.path)
                addRow(c, n)
            }
        } catch (e: Exception) {
            return withError(c, closedMessage)
        }
        return c
    }

    override fun openDocument(
        documentId: String,
        mode: String,
        signal: CancellationSignal?,
    ): ParcelFileDescriptor {
        val b = bridge() ?: throw FileNotFoundException(closedMessage)
        val path = pathOf(documentId)
        val storage = context!!.getSystemService(StorageManager::class.java)
        val handler = Handler(io.looper)
        if (mode.contains('w')) return openForWriting(b, path, handler)

        val size = try {
            propfind(b, path, 0).first().size
        } catch (e: Exception) {
            throw FileNotFoundException(path)
        }
        return storage.openProxyFileDescriptor(
            ParcelFileDescriptor.MODE_READ_ONLY,
            object : ProxyFileDescriptorCallback() {
                private val block = 1024 * 1024
                private var cachedStart = -1L
                private var cached = ByteArray(0)

                override fun onGetSize(): Long = size

                private fun load(start: Long) {
                    val end = minOf(start + block, size) - 1
                    val c = open(b, path, "GET")
                    c.setRequestProperty("Range", "bytes=$start-$end")
                    val bytes = c.inputStream.use { it.readBytes() }
                    cachedStart = start
                    cached = bytes
                }

                override fun onRead(offset: Long, readSize: Int, data: ByteArray): Int {
                    var done = 0
                    var at = offset
                    while (done < readSize && at < size) {
                        val blockStart = at / block * block
                        if (blockStart != cachedStart) load(blockStart)
                        val inBlock = (at - cachedStart).toInt()
                        val n = minOf(readSize - done, cached.size - inBlock)
                        if (n <= 0) break
                        System.arraycopy(cached, inBlock, data, done, n)
                        done += n
                        at += n
                    }
                    return done
                }

                override fun onRelease() {}
            },
            handler,
        )
    }

    /** Writes go to a temporary file and are sent to the drive when closed. */
    private fun openForWriting(b: Bridge, path: String, handler: Handler): ParcelFileDescriptor {
        val temp = File.createTempFile("gdw", ".tmp", context!!.cacheDir)
        return ParcelFileDescriptor.open(
            temp,
            ParcelFileDescriptor.MODE_WRITE_ONLY or ParcelFileDescriptor.MODE_CREATE or
                ParcelFileDescriptor.MODE_TRUNCATE,
            handler,
        ) { error ->
            try {
                if (error == null && temp.length() > 0) {
                    val c = open(b, path, "PUT")
                    c.doOutput = true
                    c.setFixedLengthStreamingMode(temp.length())
                    temp.inputStream().use { input -> c.outputStream.use { input.copyTo(it) } }
                    c.responseCode
                }
            } catch (e: Exception) {
                // The sender is told nothing more; the file simply is not added.
            } finally {
                temp.delete()
                justCreated.remove(path)
            }
        }
    }

    override fun createDocument(
        parentDocumentId: String,
        mimeType: String,
        displayName: String,
    ): String {
        val b = bridge() ?: throw FileNotFoundException(closedMessage)
        val parent = pathOf(parentDocumentId)
        val name = displayName.replace('/', '_')
        val path = if (parent.isEmpty()) name else "$parent/$name"
        if (mimeType == Document.MIME_TYPE_DIR) {
            val c = open(b, path, "MKCOL")
            if (c.responseCode !in 200..299) throw FileNotFoundException("Could not make the folder")
        } else {
            justCreated[path] = System.currentTimeMillis()
        }
        return idOf(path)
    }

    override fun deleteDocument(documentId: String) {
        val b = bridge() ?: throw FileNotFoundException(closedMessage)
        val c = open(b, pathOf(documentId), "DELETE")
        if (c.responseCode !in 200..299) throw FileNotFoundException("Could not delete")
    }

    override fun renameDocument(documentId: String, displayName: String): String? {
        val b = bridge() ?: throw FileNotFoundException(closedMessage)
        val from = pathOf(documentId)
        val parent = from.substringBeforeLast('/', "")
        val name = displayName.replace('/', '_')
        val to = if (parent.isEmpty()) name else "$parent/$name"
        val c = open(b, from, "MOVE")
        c.setRequestProperty("Destination", urlFor(b, to).toString())
        c.setRequestProperty("Overwrite", "F")
        if (c.responseCode !in 200..299) throw FileNotFoundException("Could not rename")
        return idOf(to)
    }
}
