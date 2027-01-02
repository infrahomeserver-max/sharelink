package dev.sharelink.sharelink_app

import android.Manifest
import android.app.Activity
import android.app.DownloadManager
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import android.view.View
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.Executors

/**
 * The core works with paths, but Android gives apps no paths to shared files. So chosen files are
 * copied in before sending, and received files are moved to Downloads/Sharelink.
 */
class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var picking: MethodChannel.Result? = null
    private var multicast: WifiManager.MulticastLock? = null
    private var channel: MethodChannel? = null
    private var pressed: ((String, Int) -> Unit)? = null
    private var askingToNotify: MethodChannel.Result? = null
    private var allowing: MethodChannel.Result? = null

    /** The app's own theme. It starts dark, until it has read its settings. */
    private var dark = true

    /** Null unless the user is scanning a code. */
    private var camera: QrCamera? = null
    private var askingForCamera: MethodChannel.Result? = null

    /** What another app shared, until the app takes it. Empty if it held no files. */
    private var shared: List<Uri>? = null

    // Neither folder is part of backups. The real path is used, since the core refuses links.
    private val dataFolder get() = File(noBackupFilesDir.canonicalFile, "sharelink")
    private val receiveFolder get() = File(noBackupFilesDir.canonicalFile, "received")
    private val sendFolder get() = File(cacheDir, "outgoing")

    override fun onCreate(savedInstanceState: Bundle?) {
        // When Android restores the app, or it is opened from the recent apps, the intent is an
        // old one that was handled before.
        val old = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !old) shared = sharedFiles(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        shared = sharedFiles(intent) ?: return
        channel?.invokeMethod("shared", null)
    }

    /** Null if the intent does not share anything. */
    private fun sharedFiles(intent: Intent): List<Uri>? {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return null
        // Any app can send this with any contents, so it may fail to unpack.
        val items: List<Any?> = runCatching { streams(intent) }.getOrDefault(emptyList())
        val uris = items.filterIsInstance<Uri>()
        // A file: address could point to this app's own private files, such as the device key.
        val allowed = uris.size == items.size && uris.all { it.scheme == ContentResolver.SCHEME_CONTENT }
        return if (allowed) uris else emptyList()
    }

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Any?> {
        if (intent.action == Intent.ACTION_SEND) {
            return listOf(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }
        return intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
    }

    private fun takeShared(result: MethodChannel.Result) {
        val uris = shared ?: return result.success(emptyList<String>())
        shared = null
        if (uris.isEmpty()) return result.error("files", "Sharelink can only send files", null)
        inBackground(result) { copyIn(uris) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sharelink/files")
        this.channel = channel
        // What an earlier run or screen left over. This one starts without questions.
        Notifications.clear(this)
        pressed = { button, number -> channel.invokeMethod("pressed", listOf(button, number)) }
        Notifications.onPressed = pressed
        Updater.onNotInstalled = { why -> channel.invokeMethod("notInstalled", why) }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "folders" -> inBackground(result) { folders() }
                "sealKey" -> inBackground(result) { withKey { KeySealer.seal(call.arguments<ByteArray>()!!) } }
                "openKey" -> inBackground(result) { withKey { KeySealer.open(call.arguments<ByteArray>()!!) } }
                "pick" -> pickFiles(result)
                "pickFolder" -> pick(result, Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PICK_FOLDER)
                "takeShared" -> takeShared(result)
                "clean" -> inBackground(result) { clean(call.arguments<List<String>>().orEmpty()) }
                "showDownloads" -> showDownloads(result)
                "showTheme" -> {
                    dark = call.arguments<Boolean>() == true
                    // Behind the app, for example while the keyboard opens.
                    window.setBackgroundDrawableResource(if (dark) R.color.page_dark else R.color.page_light)
                    showBars()
                    result.success(null)
                }
                "openPage" -> openPage(call.arguments<String>().orEmpty(), result)
                "openCamera" -> openCamera(result)
                "nextPicture" -> camera?.next(result) ?: result.success(null)
                "closeCamera" -> {
                    closeCamera()
                    result.success(null)
                }
                "publish" -> inBackground(result) { publish(call.arguments<List<String>>().orEmpty()) }
                "showTransfers" -> {
                    Notifications.showTransfers(this, call.arguments<List<Map<String, Any?>>>().orEmpty())
                    result.success(null)
                }
                "showOffers" -> {
                    Notifications.showOffers(this, call.arguments<List<Map<String, Any?>>>().orEmpty())
                    result.success(null)
                }
                "mustAskToNotify" -> result.success(mustAskToNotify())
                "answerToNotify" -> answerToNotify(call.arguments<Boolean>() == true, result)
                "mustAllowInstalling" -> result.success(!packageManager.canRequestPackageInstalls())
                "allowInstalling" -> allowInstalling(call.arguments<String>().orEmpty(), result)
                "allowedMeanwhile" -> result.success(allowedMeanwhile())
                "install" -> {
                    val (path, version) = call.arguments<List<String>>()!!
                    inBackground(result) { install(File(path), version) }
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Light icons in the phone's bars on the dark app, and dark ones on the light app. Flutter says so
     * too, but only when something changes, and some phones fall back to their own theme in between.
     */
    @Suppress("DEPRECATION")
    private fun showBars() {
        if (Build.VERSION.SDK_INT >= 30) {
            val both = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            window.insetsController?.setSystemBarsAppearance(if (dark) 0 else both, both)
        }
        // Also on newer phones, where some makers still look only at this.
        window.decorView.apply {
            val both = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
            systemUiVisibility = if (dark) systemUiVisibility and both.inv() else systemUiVisibility or both
        }
    }

    override fun onPostResume() {
        super.onPostResume()
        showBars()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) showBars()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        showBars()
    }

    // Without this lock, Android drops the announcements that devices are found by.
    override fun onStart() {
        super.onStart()
        Notifications.appIsVisible = true
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        multicast = wifi.createMulticastLock("sharelink").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    /** Only called when the user taps "Scan QR", which is also the only time the permission is asked for. */
    private fun openCamera(result: MethodChannel.Result) {
        closeCamera()
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            camera = QrCamera(this).also { it.open(result) }
        } else {
            askingForCamera = result
            requestPermissions(arrayOf(Manifest.permission.CAMERA), CAMERA)
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<String>, answers: IntArray) {
        super.onRequestPermissionsResult(code, permissions, answers)
        if (code == NOTIFY) {
            // Transfers work without it, so the answer does not matter here. The app now shows
            // everything once more.
            Notifications.showAgain()
            askingToNotify?.success(null)
            askingToNotify = null
        }
        if (code != CAMERA) return
        // Null if the user has left the scanner meanwhile. The camera then stays off.
        val result = askingForCamera ?: return
        askingForCamera = null
        if (answers.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            openCamera(result)
        } else {
            val why = "Sharelink may not use the camera. You can allow it in Android's settings, or use the link"
            result.error("camera", why, null)
        }
    }

    private fun closeCamera() {
        camera?.close()
        camera = null
        askingForCamera?.error("camera", "the camera was closed", null)
        askingForCamera = null
    }

    override fun onStop() {
        closeCamera()
        Notifications.appIsVisible = false
        multicast?.release()
        multicast = null
        super.onStop()
    }

    override fun onDestroy() {
        worker.shutdown()
        // Unless a new screen has already taken over.
        if (Notifications.onPressed === pressed) {
            Notifications.onPressed = null
            Notifications.clear(this)
        }
        super.onDestroy()
    }

    /**
     * Sealing replaces the key in Android's key store. If Android has closed this screen and opened
     * a new one, work that still waits here must not replace the key that the new one uses. Work
     * that has begun ends first, since the new screen waits for it.
     */
    private fun withKey(work: () -> ByteArray): ByteArray = synchronized(KeySealer) {
        if (worker.isShutdown) throw IOException("this screen is closed")
        work()
    }

    private fun inBackground(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            val done = runCatching(work)
            runOnUiThread {
                done.fold(
                    // Flutter cannot pass on Unit, and would crash the app.
                    { result.success(if (it == Unit) null else it) },
                    { result.error("files", it.message ?: "could not access the files", null) },
                )
            }
        }
    }

    /** Whether the user was never asked. Before Android 13, apps may show notifications anyway. */
    private fun mustAskToNotify(): Boolean = Build.VERSION.SDK_INT >= 33 &&
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
        !getSharedPreferences("files", Context.MODE_PRIVATE).getBoolean(ASKED, false)

    /** The app has explained what notifications are for. Android asks only after a yes. */
    private fun answerToNotify(yes: Boolean, result: MethodChannel.Result) {
        getSharedPreferences("files", Context.MODE_PRIVATE).edit().putBoolean(ASKED, true).apply()
        if (!yes || Build.VERSION.SDK_INT < 33 || askingToNotify != null) return result.success(null)
        askingToNotify = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFY)
    }

    /**
     * Shows Android's own page, after the user has tapped "Update". Android can close the app while
     * that page is open, so the version is written down for the next start.
     */
    private fun allowInstalling(version: String, result: MethodChannel.Result) {
        if (allowing != null) return result.error("files", "the page is already open", null)
        allowing = result
        // At once, since the app may be gone a moment later.
        getSharedPreferences("files", Context.MODE_PRIVATE).edit()
            .putString(UPDATE, version)
            .putLong(UPDATE_ASKED, System.currentTimeMillis())
            .commit()
        val page = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(page, INSTALL)
        } catch (e: android.content.ActivityNotFoundException) {
            allowing = null
            forgetUpdate()
            result.error("files", "this phone does not let apps install updates", null)
        }
    }

    private fun forgetUpdate() {
        getSharedPreferences("files", Context.MODE_PRIVATE).edit().remove(UPDATE).remove(UPDATE_ASKED).commit()
    }

    /**
     * The version that the user wanted when Android closed the app, if it may be installed now. Only
     * once, and not long after: the user has forgotten it by then.
     */
    private fun allowedMeanwhile(): String {
        val store = getSharedPreferences("files", Context.MODE_PRIVATE)
        val version = store.getString(UPDATE, null) ?: return ""
        val age = System.currentTimeMillis() - store.getLong(UPDATE_ASKED, 0)
        forgetUpdate()
        return if (age in 0..UPDATE_WAITS && packageManager.canRequestPackageInstalls()) version else ""
    }

    private fun install(file: File, version: String) {
        if (!file.isFile || !file.startsWith(dataFolder)) throw IOException("the download is gone")
        Updater.install(this, file, version)
    }

    private fun folders(): Map<String, String> {
        receiveFolder.mkdirs()
        return mapOf(
            "data" to dataFolder.path,
            "received" to receiveFolder.path,
            "name" to Build.MODEL,
        )
    }

    /** Deletes the copies made for sending, except those that are still needed. */
    private fun clean(needed: List<String>) {
        for (folder in sendFolder.listFiles().orEmpty()) {
            if (needed.none { File(it).startsWith(folder) }) folder.deleteRecursively()
        }
    }

    private fun pickFiles(result: MethodChannel.Result) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        pick(result, intent, PICK)
    }

    private fun pick(result: MethodChannel.Result, intent: Intent, code: Int) {
        if (picking != null) return result.error("files", "the file picker is already open", null)
        picking = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, code)
        } catch (e: android.content.ActivityNotFoundException) {
            picking = null
            result.error("files", "this device has no file picker", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == INSTALL) {
            // Null if this screen is a new one. The app then asks for allowedMeanwhile.
            val result = allowing ?: return
            allowing = null
            forgetUpdate()
            // The page returns no answer of its own.
            return result.success(packageManager.canRequestPackageInstalls())
        }
        if (requestCode != PICK && requestCode != PICK_FOLDER) {
            @Suppress("DEPRECATION")
            return super.onActivityResult(requestCode, resultCode, data)
        }
        val result = picking ?: return
        picking = null
        if (requestCode == PICK_FOLDER) {
            val tree = data?.data
            if (resultCode != Activity.RESULT_OK || tree == null) return result.success(null)
            return inBackground(result) { copyFolderIn(tree) }
        }
        val clip = data?.clipData
        val uris = when {
            resultCode != Activity.RESULT_OK -> emptyList()
            clip != null -> (0 until clip.itemCount).map { clip.getItemAt(it).uri }
            else -> listOfNotNull(data?.data)
        }
        inBackground(result) { copyIn(uris) }
    }

    private fun copyIn(uris: List<Uri>): List<String> =
        withNewCopy { folder -> uris.map { uri -> copyIn(uri, folder).path } }

    /** Runs [copy] with a new folder, which is deleted again if that fails. */
    private fun <T> withNewCopy(copy: (File) -> T): T {
        val folder = File(sendFolder, System.nanoTime().toString())
        if (!folder.mkdirs()) throw IOException("there is no space for a copy of the files")
        try {
            return copy(folder)
        } catch (e: Exception) {
            folder.deleteRecursively()
            throw e
        }
    }

    /** Copies a chosen folder with everything in it. Fails rather than leaving something out. */
    private fun copyFolderIn(tree: Uri): String = withNewCopy { copy ->
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
        val nameOnly = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
        val rootName = contentResolver.query(rootUri, nameOnly, null, null, null)?.use { row ->
            if (row.moveToFirst()) row.getString(row.getColumnIndexOrThrow(nameOnly[0])) else null
        }
        val root = freeName(copy, rootName, "folder")
        makeFolder(root)

        var count = 0
        val folders = ArrayDeque(listOf(rootId to root))
        while (folders.isNotEmpty()) {
            val (id, folder) = folders.removeLast()
            for (entry in entries(tree, id, folder.name)) {
                if (++count > MAX_ENTRIES) throw IOException("the folder has too many files")
                if (entry.isFolder) {
                    val target = freeName(folder, entry.name, "folder")
                    makeFolder(target)
                    folders.addLast(entry.id to target)
                } else {
                    copyIn(DocumentsContract.buildDocumentUriUsingTree(tree, entry.id), folder)
                }
            }
        }
        root.path
    }

    private class Entry(val id: String, val name: String?, val isFolder: Boolean)

    private fun entries(tree: Uri, id: String, folderName: String): List<Entry> {
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val rows = contentResolver.query(children, columns, null, null, null)
            ?: throw IOException("could not open $folderName")
        return rows.use { row ->
            // Cloud storage may answer before it knows all files.
            if (row.extras?.getBoolean(DocumentsContract.EXTRA_LOADING) == true) {
                throw IOException("$folderName is still loading. Try again in a moment")
            }
            if (row.extras?.getString(DocumentsContract.EXTRA_ERROR) != null) {
                throw IOException("could not read all of $folderName")
            }
            // Some apps return other columns than asked for.
            val (idColumn, nameColumn, typeColumn) = columns.map { row.getColumnIndexOrThrow(it) }
            val found = mutableListOf<Entry>()
            while (row.moveToNext()) {
                val isFolder = row.getString(typeColumn) == DocumentsContract.Document.MIME_TYPE_DIR
                found.add(Entry(row.getString(idColumn), row.getString(nameColumn), isFolder))
            }
            // Two files can have the same name. A fixed order gives them the same new names next
            // time, which resuming needs.
            found.sortedBy { it.id }
        }
    }

    private fun makeFolder(folder: File) {
        if (!folder.mkdir()) throw IOException("could not copy the folder ${folder.name}")
    }

    /** The name comes from another app, so it must not lead out of the folder. */
    private fun freeName(folder: File, name: String?, otherwise: String): File {
        val safe = name.orEmpty().replace('/', '_').replace('\u0000', '_')
            .takeUnless { it.isBlank() || it == "." || it == ".." } ?: otherwise
        var target = File(folder, safe)
        var number = 1
        while (target.exists()) target = File(folder, "${number++}-$safe")
        return target
    }

    private fun copyIn(uri: Uri, folder: File): File {
        var name: String? = null
        var modified = 0L
        contentResolver.query(uri, null, null, null, null)?.use { row ->
            if (row.moveToFirst()) {
                val nameColumn = row.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val timeColumn = row.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                if (nameColumn >= 0) name = row.getString(nameColumn)
                if (timeColumn >= 0) modified = row.getLong(timeColumn)
            }
        }
        val target = freeName(folder, name, "file")
        val input = contentResolver.openInputStream(uri)
            ?: throw IOException("could not open ${target.name}")
        input.use { from -> target.outputStream().use { to -> copy("in", from, to) } }
        // Sending the same file again resumes only if its time is the same.
        if (modified > 0) target.setLastModified(modified)
        return target
    }

    /** Also logs the speed of a large copy, without its name, since the core does not see it. */
    private fun copy(where: String, from: InputStream, to: OutputStream) {
        val start = SystemClock.elapsedRealtime()
        val bytes = from.copyTo(to, BUFFER)
        val time = SystemClock.elapsedRealtime() - start
        if (bytes > 10_000_000) Log.i("Sharelink", "Copied $where: ${bytes / 1_000_000} MB in $time ms")
    }

    /**
     * Shows the folder and not the file: Android may have saved it under another name, and a file
     * from another device should not be opened by accident. Not every phone can show this folder, so
     * the list of downloads is the second choice.
     */
    private fun showDownloads(result: MethodChannel.Result) {
        val folder = DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents",
            "primary:Download/Sharelink",
        )
        val choices = listOf(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(folder, DocumentsContract.Document.MIME_TYPE_DIR),
            Intent(DownloadManager.ACTION_VIEW_DOWNLOADS),
        )
        // Fails if no app can show it, or if that app does not allow it.
        if (choices.any { runCatching { startActivity(it) }.isSuccess }) {
            result.success(null)
        } else {
            result.error("files", "this device has no app that shows Downloads", null)
        }
    }

    /** Opens a page in the browser. Only web pages, never another app's content. */
    private fun openPage(url: String, result: MethodChannel.Result) {
        val page = Uri.parse(url)
        val opened = page.scheme == "https" &&
            runCatching { startActivity(Intent(Intent.ACTION_VIEW, page)) }.isSuccess
        if (opened) result.success(null) else result.error("files", "could not open the browser", null)
    }

    /** Moves files to Downloads, including those that an earlier run did not get to. */
    private fun publish(paths: List<String>) {
        val store = getSharedPreferences("files", Context.MODE_PRIVATE)
        val waiting = store.getStringSet(WAITING, null).orEmpty() + paths
        store.edit().putStringSet(WAITING, waiting).commit()
        var problem: Throwable? = null
        for (path in waiting) {
            val file = File(path)
            val moved = runCatching {
                if (file.isFile && file.startsWith(receiveFolder)) moveToDownloads(file)
            }
            moved.exceptionOrNull()?.let {
                // Stays on the list for the next time. A file from an earlier transfer must not
                // make this one look failed.
                if (path in paths && problem == null) problem = it
            }
            if (moved.isFailure) continue
            val left = store.getStringSet(WAITING, null).orEmpty() - path
            store.edit().putStringSet(WAITING, left).commit()
        }
        problem?.let { throw it }
    }

    private fun moveToDownloads(file: File) {
        val folder = file.parentFile?.relativeTo(receiveFolder)?.path.orEmpty()
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
            put(MediaStore.MediaColumns.RELATIVE_PATH, "Download/Sharelink/$folder")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException("could not save ${file.name} in Downloads")
        try {
            val output = contentResolver.openOutputStream(uri)
                ?: throw IOException("could not save ${file.name} in Downloads")
            output.use { to -> file.inputStream().use { from -> copy("to Downloads", from, to) } }
            val ready = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            contentResolver.update(uri, ready, null, null)
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            throw e
        }
        file.delete()
        // Deleting a folder that still has files in it fails, which ends the loop.
        var parent = file.parentFile
        while (parent != null && parent != receiveFolder && parent.delete()) parent = parent.parentFile
    }

    private companion object {
        const val PICK = 1
        const val NOTIFY = 2
        const val PICK_FOLDER = 3
        const val CAMERA = 4
        const val INSTALL = 5

        /** Receivers refuse more files than this. */
        const val MAX_ENTRIES = 200_000
        const val BUFFER = 1 shl 20
        const val WAITING = "waiting"
        const val ASKED = "asked to notify"
        const val UPDATE = "update to"
        const val UPDATE_ASKED = "update asked at"

        /** An hour, in milliseconds. */
        const val UPDATE_WAITS = 3_600_000L
    }
}
