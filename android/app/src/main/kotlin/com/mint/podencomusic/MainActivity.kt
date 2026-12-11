package com.mint.podencomusic

import android.Manifest
import android.annotation.TargetApi
import android.content.ActivityNotFoundException
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors

/**
 * 把下载好的音频放进系统 Music 目录。
 *
 * 分两条路：
 *   Android 10（API 29）及以上 —— 走 MediaStore.Audio，写自己插入的条目不需要任何权限。
 *   Android 9 及以下        —— 老的公共目录直接写文件，必须先拿到 WRITE_EXTERNAL_STORAGE。
 *
 * 为什么不存 app 私有目录：那样系统音乐播放器里根本看不到，文件管理器也要翻好几层。
 * 用户要的是「下载完就能在系统里直接听」。
 *
 * 基类是 AudioServiceActivity（FlutterActivity 的子类）：audio_service
 * 要靠它在引擎就绪前接管 MediaButton / 服务生命周期，播放时才能拉起
 * 带媒体通知的前台服务。
 */
class MainActivity : AudioServiceActivity() {

    private data class PendingSave(
        val sourcePath: String,
        val fileName: String,
        val mimeType: String,
        val result: MethodChannel.Result,
        val isVideo: Boolean = false,
    )

    /** 等用户点完权限弹窗后要继续的保存任务 */
    private var pendingSave: PendingSave? = null

    /** 等用户在 Shizuku 授权框点完后要回话的通道结果 */
    private var pendingShizukuResult: MethodChannel.Result? = null

    /** 主线程 Handler：后台线程做完 IO 后回到这里调 result（通道回包必须在主线程）。 */
    private val mainHandler = Handler(Looper.getMainLooper())

    /**
     * 文件 IO（合流、复制进 MediaStore）放这里跑。MethodChannel 回调在主线程，
     * 几百 MB 的视频同步读写几秒就会触发 ANR。单线程：同一时间只做一件，
     * 不会两个任务抢同一个临时文件。
     */
    private val ioExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToMusic" -> handleSave(call, result)
                    "saveToVideo" -> handleSaveVideo(call, result)
                    "muxDashToMp4" -> handleMuxDash(call, result)
                    "saveText" -> handleSaveText(call, result)
                    "readText" -> handleReadText(call, result)
                    "listMusic" -> result.success(listMusic())
                    "hasPermission" -> result.success(hasStoragePermission())
                    "getFreeSpace" -> result.success(getFreeSpace())
                    "openMusicFolder" -> result.success(openMusicFolder())
                    "openVideoFolder" -> result.success(openVideoFolder())
                    "openExportFolder" -> result.success(openFolderIn(Environment.DIRECTORY_DOWNLOADS))
                    "ensureNotificationPermission" -> {
                        ensureNotificationPermission()
                        result.success(true)
                    }
                    "getVivoWhitelist" -> result.success(getVivoWhitelist())
                    "setVivoWhitelist" -> {
                        val json = call.argument<String>("json")
                        if (json.isNullOrEmpty()) {
                            result.error("bad_args", "json 不能为空", null)
                        } else {
                            result.success(setVivoWhitelist(json))
                        }
                    }
                    "vivoWhitelistEnv" -> result.success(
                        mapOf(
                            "shizukuAlive" to shizukuAlive(),
                            "shizukuGranted" to shizukuGranted(),
                            "canWriteSettings" to Settings.System.canWrite(this),
                        ),
                    )
                    "vivoShizukuRequestPermission" -> {
                        // Shizuku 的授权框是异步的：先挂起通道结果，
                        // 用户点完在 onRequestPermissionResult 里回话
                        pendingShizukuResult = result
                        Shizuku.requestPermission(REQUEST_SHIZUKU)
                    }
                    "openVivoWriteSettings" -> result.success(openVivoWriteSettings())
                    else -> result.notImplemented()
                }
            }

        // B站网页登录：拉起独立 WebView 页面，登录成功后回传整串 Cookie。
        // 不引第三方 WebView 插件，登录页走原生 Activity（见 BiliLoginActivity）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BILI_LOGIN_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "login" -> {
                        if (pendingBiliLogin != null) {
                            result.error("busy", "登录页已经打开了", null)
                            return@setMethodCallHandler
                        }
                        pendingBiliLogin = result
                        startActivityForResult(
                            Intent(this, BiliLoginActivity::class.java)
                                .putExtra(
                                    BiliLoginActivity.EXTRA_USER_AGENT,
                                    call.argument<String>("ua"),
                                ),
                            REQUEST_BILI_LOGIN,
                        )
                    }
                    "isSupported" -> result.success(true)
                    else -> result.notImplemented()
                }
            }

        Shizuku.addRequestPermissionResultListener(shizukuPermissionListener)
    }

    // ── 保存 ─────────────────────────────────────────────────

    private fun handleSave(call: MethodCall, result: MethodChannel.Result) =
        startSave(call, result, isVideo = false)

    /** B站视频：和音频共用校验/权限流程，只是最终落进 Movies 而不是 Music。 */
    private fun handleSaveVideo(call: MethodCall, result: MethodChannel.Result) =
        startSave(call, result, isVideo = true)

    private fun startSave(call: MethodCall, result: MethodChannel.Result, isVideo: Boolean) {
        val sourcePath = call.argument<String>("path")
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType")
            ?: if (isVideo) "video/mp4" else "audio/mpeg"

        if (sourcePath.isNullOrEmpty() || fileName.isNullOrEmpty()) {
            result.error("bad_args", "path 和 fileName 不能为空", null)
            return
        }
        if (!File(sourcePath).exists()) {
            result.error("source_missing", "临时文件不存在：$sourcePath", null)
            return
        }

        val job = PendingSave(sourcePath, fileName, mimeType, result, isVideo)

        // Android 10 起，往 MediaStore 插入自己的媒体条目不需要权限
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q || hasStoragePermission()) {
            runSave(job)
            return
        }

        // 老系统：先把任务挂起，弹权限框，用户点完在 onRequestPermissionsResult 里接着做
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pendingSave = job
            requestPermissions(
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                REQUEST_WRITE,
            )
        } else {
            // API 23 以下是安装时授权，直接写
            runSave(job)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_BILI_LOGIN) {
            val pending = pendingBiliLogin
            pendingBiliLogin = null
            // 用户点「关闭」或返回键：resultCode 是 CANCELED，回 null 让 Dart 侧
            // 知道是主动放弃，而不是登录失败（两者提示语不同）
            pending?.success(
                if (resultCode == RESULT_OK) data?.getStringExtra(BiliLoginActivity.EXTRA_COOKIE)
                else null,
            )
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_WRITE) return

        val job = pendingSave ?: return
        pendingSave = null

        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            runSave(job)
        } else {
            job.result.error(
                "permission_denied",
                if (job.isVideo) "没有存储权限，无法保存到 Movies 目录"
                else "没有存储权限，无法保存到 Music 目录",
                null,
            )
        }
    }

    private fun runSave(job: PendingSave) {
        // 复制整个文件进 MediaStore 是阻塞 IO，放后台线程，回包切回主线程
        ioExecutor.execute {
            try {
                val location = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    if (job.isVideo) {
                        saveVideoWithMediaStore(job.sourcePath, job.fileName, job.mimeType)
                    } else {
                        saveWithMediaStore(job.sourcePath, job.fileName, job.mimeType)
                    }
                } else {
                    if (job.isVideo) {
                        saveVideoWithFile(job.sourcePath, job.fileName, job.mimeType)
                    } else {
                        saveWithFile(job.sourcePath, job.fileName)
                    }
                }
                mainHandler.post { job.result.success(location) }
            } catch (e: Exception) {
                mainHandler.post {
                    job.result.error("save_failed", e.message ?: "保存失败", null)
                }
            }
        }
    }

    // ── B站 DASH 原生合流 ────────────────────────────────────

    /**
     * 把 B站 DASH 的视频轨和音轨合成一个 mp4。
     *
     * 两条轨都是已经编码好的压缩流（H.264/HEVC + AAC），这里只换容器，
     * 不解码、不重编码：MediaExtractor 读 sample + 微秒时间戳，
     * MediaMuxer 按时间戳交错写回一个 MPEG-4 文件。
     *
     * 不依赖 ffmpeg，也不用把视频字节通过 MethodChannel 搬来搬去 ——
     * Dart 侧只传三个文件路径。
     */
    private fun handleMuxDash(call: MethodCall, result: MethodChannel.Result) {
        val videoPath = call.argument<String>("videoPath")
        val audioPath = call.argument<String>("audioPath")
        val outputPath = call.argument<String>("outputPath")
        if (videoPath.isNullOrEmpty() || audioPath.isNullOrEmpty() || outputPath.isNullOrEmpty()) {
            result.error("bad_args", "videoPath / audioPath / outputPath 不能为空", null)
            return
        }
        if (!File(videoPath).exists() || !File(audioPath).exists()) {
            result.error("source_missing", "DASH 临时文件不存在", null)
            return
        }

        // 几百 MB 的 sample 读写在主线程上会 ANR，挪到 IO 线程
        ioExecutor.execute {
            try {
                muxDashToMp4(videoPath, audioPath, outputPath)
                mainHandler.post { result.success(outputPath) }
            } catch (e: Exception) {
                // 中途失败别在缓存里留一个半截的 mp4
                try {
                    File(outputPath).delete()
                } catch (_: Exception) {
                }
                mainHandler.post {
                    result.error("mux_failed", e.message ?: "原生合流失败", null)
                }
            }
        }
    }

    /** 在 MediaExtractor 里按 MIME 前缀找第一条可用轨。 */
    private fun findTrack(extractor: MediaExtractor, prefixes: List<String>): Int {
        for (i in 0 until extractor.trackCount) {
            val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (prefixes.any { mime.startsWith(it) }) return i
        }
        throw IllegalStateException("没有可用的音视频轨：${prefixes.joinToString("/")}")
    }

    private fun muxDashToMp4(videoPath: String, audioPath: String, outputPath: String) {
        val out = File(outputPath)
        if (out.exists() && !out.delete()) {
            throw IllegalStateException("无法覆盖输出文件：${out.absolutePath}")
        }

        val video = MediaExtractor()
        val audio = MediaExtractor()
        var muxer: MediaMuxer? = null
        try {
            video.setDataSource(videoPath)
            audio.setDataSource(audioPath)

            // 只认 H.264 / HEVC 视频 + AAC 音频：B站下载器挑流时也优先 avc。
            // av01 在老设备上 MediaMuxer / 解码器都可能不支持，宁可不走这条。
            val vi = findTrack(video, listOf("video/avc", "video/hevc"))
            val ai = findTrack(audio, listOf("audio/mp4a-latm"))
            video.selectTrack(vi)
            audio.selectTrack(ai)

            muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val vOut = muxer.addTrack(video.getTrackFormat(vi))
            val aOut = muxer.addTrack(audio.getTrackFormat(ai))
            muxer.start()

            // 单个 4K 视频 sample 也到不了 16MB，留足余量，免得 readSampleData 截断
            val vBuf = ByteBuffer.allocateDirect(16 * 1024 * 1024)
            val aBuf = ByteBuffer.allocateDirect(512 * 1024)
            val vInfo = MediaCodec.BufferInfo()
            val aInfo = MediaCodec.BufferInfo()

            fun read(extractor: MediaExtractor, buf: ByteBuffer, info: MediaCodec.BufferInfo): Boolean {
                info.set(0, 0, 0, 0)
                buf.clear()
                val size = extractor.readSampleData(buf, 0)
                if (size < 0) return false
                info.size = size
                info.presentationTimeUs = extractor.sampleTime
                info.flags = extractor.sampleFlags
                return true
            }

            var vReady = read(video, vBuf, vInfo)
            var aReady = read(audio, aBuf, aInfo)

            // 两条轨的 sampleTime 都是微秒，直接比大小交错写，不需要换时间基
            while (vReady || aReady) {
                if (vReady && (!aReady || vInfo.presentationTimeUs <= aInfo.presentationTimeUs)) {
                    vBuf.position(0)
                    vBuf.limit(vInfo.size)
                    muxer.writeSampleData(vOut, vBuf, vInfo)
                    video.advance()
                    vReady = read(video, vBuf, vInfo)
                } else {
                    aBuf.position(0)
                    aBuf.limit(aInfo.size)
                    muxer.writeSampleData(aOut, aBuf, aInfo)
                    audio.advance()
                    aReady = read(audio, aBuf, aInfo)
                }
            }
            muxer.stop()
        } catch (e: Exception) {
            // start() 之后出错也要 stop，否则 release() 会留下损坏的容器
            try {
                muxer?.stop()
            } catch (_: Exception) {
            }
            throw e
        } finally {
            try {
                muxer?.release()
            } catch (_: Exception) {
            }
            video.release()
            audio.release()
        }
    }

    /**
     * Android 10+ 的正路。IS_PENDING 先占位、写完再置 0，
     * 这样正在写的文件不会被音乐 App 扫到半截内容。
     *
     * 不写 TITLE / ARTIST：这两列会在媒体扫描时被文件内嵌标签覆盖，
     * 写了也留不住，属于做无用功。
     */
    @TargetApi(Build.VERSION_CODES.Q)
    private fun saveWithMediaStore(
        sourcePath: String,
        fileName: String,
        mimeType: String,
    ): String {
        val collection = MediaStore.Audio.Media.getContentUri(
            MediaStore.VOLUME_EXTERNAL_PRIMARY,
        )
        val relativePath = "${Environment.DIRECTORY_MUSIC}/$FOLDER"

        // 同名条目先删掉，否则重复下载会在音乐库里堆出一串同名的「幽灵歌曲」
        contentResolver.query(
            collection,
            arrayOf(MediaStore.Audio.Media._ID),
            "${MediaStore.Audio.Media.RELATIVE_PATH}=? AND ${MediaStore.Audio.Media.DISPLAY_NAME}=?",
            arrayOf("$relativePath/", fileName),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getLong(0)
                contentResolver.delete(
                    ContentUris.withAppendedId(collection, id),
                    null,
                    null,
                )
            }
        }

        val values = ContentValues().apply {
            put(MediaStore.Audio.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Audio.Media.MIME_TYPE, mimeType)
            put(MediaStore.Audio.Media.RELATIVE_PATH, relativePath)
            put(MediaStore.Audio.Media.IS_PENDING, 1)
        }

        val uri = contentResolver.insert(collection, values)
            ?: throw IllegalStateException("MediaStore 插入失败")

        try {
            contentResolver.openOutputStream(uri)?.use { output ->
                File(sourcePath).inputStream().use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("无法打开输出流")
        } catch (e: Exception) {
            // 写失败就把占位条目删掉，别留一个 0 字节的空壳
            contentResolver.delete(uri, null, null)
            throw e
        }

        values.clear()
        values.put(MediaStore.Audio.Media.IS_PENDING, 0)
        contentResolver.update(uri, values, null, null)

        return uri.toString()
    }

    /**
     * B站视频归档：Android 10+ 走 MediaStore.Video，落在 Movies/PodencoMusic。
     *
     * 和音频走不同 collection，否则系统会把 mp4 当歌曲扫进音乐库。
     * 同名条目先删掉，重复下载不会在相册里堆出一串副本。
     */
    @TargetApi(Build.VERSION_CODES.Q)
    private fun saveVideoWithMediaStore(
        sourcePath: String,
        fileName: String,
        mimeType: String,
    ): String {
        val collection = MediaStore.Video.Media.getContentUri(
            MediaStore.VOLUME_EXTERNAL_PRIMARY,
        )
        val relativePath = "${Environment.DIRECTORY_MOVIES}/$FOLDER"

        contentResolver.query(
            collection,
            arrayOf(MediaStore.Video.Media._ID),
            "${MediaStore.Video.Media.RELATIVE_PATH}=? AND ${MediaStore.Video.Media.DISPLAY_NAME}=?",
            arrayOf("$relativePath/", fileName),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getLong(0)
                // 卸载重装后旧条目不归新安装所有，删除会抛 SecurityException。
                // 删不掉就留着：下面的 insert 会被 MediaStore 自动改名（xxx (1).mp4），
                // 不能因为旧副本删不了就让这次下载整体失败。
                try {
                    contentResolver.delete(
                        ContentUris.withAppendedId(collection, id),
                        null,
                        null,
                    )
                } catch (_: SecurityException) {
                }
            }
        }

        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Video.Media.MIME_TYPE, mimeType)
            put(MediaStore.Video.Media.RELATIVE_PATH, relativePath)
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }

        val uri = contentResolver.insert(collection, values)
            ?: throw IllegalStateException("MediaStore 插入失败")

        try {
            contentResolver.openOutputStream(uri)?.use { output ->
                File(sourcePath).inputStream().use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("无法打开输出流")
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            throw e
        }

        values.clear()
        values.put(MediaStore.Video.Media.IS_PENDING, 0)
        contentResolver.update(uri, values, null, null)

        return uri.toString()
    }

    /** Android 9 及以下：直接写公共 Movies 目录，写完通知媒体库扫描。 */
    @Suppress("DEPRECATION")
    private fun saveVideoWithFile(
        sourcePath: String,
        fileName: String,
        mimeType: String,
    ): String {
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES),
            FOLDER,
        )
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("无法创建目录：${dir.absolutePath}")
        }

        val target = File(dir, fileName)
        File(sourcePath).copyTo(target, overwrite = true)
        MediaScannerConnection.scanFile(
            this,
            arrayOf(target.absolutePath),
            arrayOf(mimeType),
            null,
        )
        return target.absolutePath
    }

    /**
     * 把一段文本写进「下载/PodencoMusic」。歌单导出走这里。
     *
     * 为什么不复用 saveToMusic：那条路进的是 MediaStore.Audio，
     * 文本文件会被系统音乐 App 当成一首歌扫出来。文本属于 Downloads。
     */
    private fun handleSaveText(call: MethodCall, result: MethodChannel.Result) {
        val fileName = call.argument<String>("fileName")
        val content = call.argument<String>("content")
        if (fileName.isNullOrEmpty() || content == null) {
            result.error("bad_args", "fileName 和 content 不能为空", null)
            return
        }

        // Android 10 起写自己的 Downloads 条目免权限；9 及以下要先有存储权限
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q && !hasStoragePermission()) {
            result.error("permission_denied", "导出需要存储权限", null)
            return
        }

        try {
            result.success(saveTextToDownloads(fileName, content))
        } catch (e: Exception) {
            result.error("save_failed", e.message ?: "导出失败", null)
        }
    }

    /**
     * 读回「下载/PodencoMusic」里的文本文件。存档快照冷启动恢复走这条。
     * 找不到或读失败都回 null —— 上层按「没有快照」处理，不打断启动。
     */
    private fun handleReadText(call: MethodCall, result: MethodChannel.Result) {
        val fileName = call.argument<String>("fileName")
        if (fileName.isNullOrEmpty()) {
            result.error("bad_args", "fileName 不能为空", null)
            return
        }
        result.success(readTextFromDownloads(fileName))
    }

    private fun readTextFromDownloads(fileName: String): String? = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = MediaStore.Downloads.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY,
            )
            val relativePath = "${Environment.DIRECTORY_DOWNLOADS}/$FOLDER"
            var found: String? = null
            contentResolver.query(
                collection,
                arrayOf(MediaStore.Downloads._ID),
                "${MediaStore.Downloads.RELATIVE_PATH}=? AND ${MediaStore.Downloads.DISPLAY_NAME}=?",
                arrayOf("$relativePath/", fileName),
                null,
            )?.use { cursor ->
                if (cursor.moveToNext()) {
                    val id = cursor.getLong(0)
                    val uri = ContentUris.withAppendedId(collection, id)
                    contentResolver.openInputStream(uri)?.use { input ->
                        found = input.bufferedReader(Charsets.UTF_8).readText()
                    }
                }
            }
            found
        } else {
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                FOLDER,
            )
            val file = File(dir, fileName)
            if (file.exists()) file.readText(Charsets.UTF_8) else null
        }
    } catch (_: Exception) {
        null
    }

    private fun saveTextToDownloads(fileName: String, content: String): String {
        val mimeType =
            if (fileName.endsWith(".json", ignoreCase = true)) {
                "application/json"
            } else {
                "audio/x-mpegurl"
            }
        val relativePath = "${Environment.DIRECTORY_DOWNLOADS}/$FOLDER"
        val bytes = content.toByteArray(Charsets.UTF_8)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = MediaStore.Downloads.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY,
            )

            // 同名条目先删：反复导出同一个歌单不该在下载目录里堆一串副本
            contentResolver.query(
                collection,
                arrayOf(MediaStore.Downloads._ID),
                "${MediaStore.Downloads.RELATIVE_PATH}=? AND ${MediaStore.Downloads.DISPLAY_NAME}=?",
                arrayOf("$relativePath/", fileName),
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val id = cursor.getLong(0)
                    contentResolver.delete(
                        ContentUris.withAppendedId(collection, id),
                        null,
                        null,
                    )
                }
            }

            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(MediaStore.Downloads.RELATIVE_PATH, relativePath)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }

            val uri = contentResolver.insert(collection, values)
                ?: throw IllegalStateException("MediaStore 插入失败")

            try {
                contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                    ?: throw IllegalStateException("无法打开输出流")
            } catch (e: Exception) {
                // 写失败删掉占位，别留 0 字节空壳
                contentResolver.delete(uri, null, null)
                throw e
            }

            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)

            return uri.toString()
        }

        // Android 9 及以下：直接写公共下载目录，写完通知媒体库
        @Suppress("DEPRECATION")
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
            FOLDER,
        )
        if (!dir.exists()) dir.mkdirs()
        val file = File(dir, fileName)
        file.writeText(content, Charsets.UTF_8)
        MediaScannerConnection.scanFile(this, arrayOf(file.absolutePath), arrayOf(mimeType), null)
        return file.absolutePath
    }

    /** Android 9 及以下：直接往公共目录写文件，写完通知媒体库扫描 */    @Suppress("DEPRECATION")
    private fun saveWithFile(sourcePath: String, fileName: String): String {
        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC),
            FOLDER,
        )
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("无法创建目录：${dir.absolutePath}")
        }

        val target = File(dir, fileName)
        File(sourcePath).copyTo(target, overwrite = true)

        // 不扫的话音乐 App 要等下次开机才看得到
        MediaScannerConnection.scanFile(this, arrayOf(target.absolutePath), null, null)

        return target.absolutePath
    }

    // ── 通知权限 ─────────────────────────────────────────────

    /**
     * Android 13（API 33）起，通知要运行时授权才会显示。媒体通知是
     * 「灵动岛」类胶囊、锁屏控制和线控的载体，启动时尽力申请一次；
     * 被拒不阻塞任何功能，用户随时可以在系统设置里补开。
     */
    private fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) return
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_NOTIFICATIONS,
        )
    }

    // ── vivo 原子随身听白名单 ─────────────────────────────────

    /**
     * vivo / iQOO（OriginOS 4）原子随身听的音源白名单存在 system settings
     * 表里，key 是 musicwidget_list_pkg_type_key。两条写入通道自动选路：
     *
     *   Shizuku 在线  → 以 shell 身份执行 settings put（与社区 ADB 教程
     *                   完全等效，保真度最高）；
     *   否则          → Settings API 直写（需用户授予「修改系统设置」）。
     *
     * key 不存在（非 vivo 设备 / 新版 OriginOS 换了实现）返回 null。
     */
    private fun getVivoWhitelist(): String? = runCatching {
        // Shizuku 优先（shell 身份，与社区 ADB 教程完全等效）；
        // 执行失败（反射不可用 / 命令报错）时退回 Settings API 直读
        if (shizukuReady()) shizukuGet() ?: fallbackRead() else fallbackRead()
    }.getOrNull()

    private fun setVivoWhitelist(json: String): Boolean {
        // Shizuku 优先，失败（未授权 / 反射不可用）时退回 WRITE_SETTINGS
        if (shizukuReady() && shizukuPut(json)) return true
        return runCatching {
            Settings.System.putString(contentResolver, VIVO_WHITELIST_KEY, json)
        }.getOrDefault(false)
    }

    /**
     * Shizuku 以 shell 身份执行命令，返回 (stdout, 退出码)。
     *
     * 为什么反射：API 13 的 Shizuku.newProcess 是 private 的（官方只推
     * bindUserService 的 AIDL 服务路线），但一次性 settings 命令不值得
     * 背一套服务生命周期。签名哪天变了 runCatching 会兜住，自动退回
     * 「修改系统设置」通道，无副作用。
     */
    private fun shizukuExec(command: String): Pair<String, Int>? = runCatching {
        val method = Shizuku::class.java.getDeclaredMethod(
            "newProcess",
            Array<String>::class.java,
            Array<String>::class.java,
            String::class.java,
        )
        method.isAccessible = true
        val proc = method.invoke(
            null,
            arrayOf("sh", "-c", command),
            null,
            null,
        ) as Process
        try {
            val out = proc.inputStream.bufferedReader().readText().trim()
            val code = proc.waitFor()
            out to code
        } finally {
            proc.destroy()
        }
    }.getOrNull()

    private fun shizukuGet(): String? {
        val result =
            shizukuExec("settings get system $VIVO_WHITELIST_KEY") ?: return null
        if (result.second != 0) return null
        val out = result.first
        return if (out.isEmpty() || out == "null") null else out
    }

    private fun shizukuPut(json: String): Boolean {
        // json 里只有双引号，shell 单引号包裹不会冲突
        val result =
            shizukuExec("settings put system $VIVO_WHITELIST_KEY '$json'")
                ?: return false
        return result.second == 0
    }

    private fun shizukuAlive(): Boolean = runCatching { Shizuku.pingBinder() }.getOrDefault(false)

    private fun shizukuGranted(): Boolean = runCatching {
        Shizuku.pingBinder() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
    }.getOrDefault(false)

    private fun shizukuReady(): Boolean = shizukuAlive() && shizukuGranted()

    /** 不经 Shizuku 的兜底读法：Settings API（需已授予「修改系统设置」才能写） */
    private fun fallbackRead(): String? =
        Settings.System.getString(contentResolver, VIVO_WHITELIST_KEY)

    private val shizukuPermissionListener =
        Shizuku.OnRequestPermissionResultListener { _, grantResult ->
            pendingShizukuResult?.success(
                grantResult == PackageManager.PERMISSION_GRANTED,
            )
            pendingShizukuResult = null
        }

    /** 跳到系统的「修改系统设置」授权页，让用户手动打开开关 */
    private fun openVivoWriteSettings(): Boolean = try {
        startActivity(
            Intent(
                Settings.ACTION_MANAGE_WRITE_SETTINGS,
                Uri.parse("package:$packageName"),
            ),
        )
        true
    } catch (e: Exception) {
        false
    }

    // ── 查询已下载 ───────────────────────────────────────────

    /** 列出 Music/PodencoMusic 下已有的文件名，Dart 侧用它判断哪些歌已经下过 */
    private fun listMusic(): List<String> {
        val names = mutableListOf<String>()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = MediaStore.Audio.Media.getContentUri(
                MediaStore.VOLUME_EXTERNAL_PRIMARY,
            )
            contentResolver.query(
                collection,
                arrayOf(MediaStore.Audio.Media.DISPLAY_NAME),
                "${MediaStore.Audio.Media.RELATIVE_PATH} LIKE ?",
                arrayOf("${Environment.DIRECTORY_MUSIC}/$FOLDER/%"),
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    cursor.getString(0)?.let { names.add(it) }
                }
            }
        } else if (hasStoragePermission()) {
            // 老系统没权限时读不到，返回空列表即可，不影响下载
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC),
                FOLDER,
            )
            dir.listFiles()?.forEach { names.add(it.name) }
        }

        return names
    }

    private fun hasStoragePermission(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) return true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED
    }

    // ── 磁盘空间与打开目录 ───────────────────────────────────

    /**
     * Music 目录所在卷的剩余字节数，批量下载前 Dart 侧拿来检查磁盘。
     * 老系统没权限时 StatFs 也会抛异常，统一吞掉返回 null —— 检查是尽力而为。
     */
    private fun getFreeSpace(): Long? = try {
        @Suppress("DEPRECATION")
        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC)
        StatFs(dir.path).availableBytes
    } catch (e: Exception) {
        null
    }

    /**
     * 用系统文件管理器打开 Music/PodencoMusic。
     *
     * 目录没有直接「打开」的 API，走 DocumentsUI 的目录浏览 intent ——
     * buildDocumentUri 指到 primary:Music/PodencoMusic，各家文件管理器
     * （DocumentsUI、小米文件管理等）都认这个格式。打不开返回 false，
     * Dart 侧提示用户去系统音乐 App 找。
     */
    private fun openMusicFolder(): Boolean = openFolderIn(Environment.DIRECTORY_MUSIC)

    /** 用系统文件管理器打开 Movies/PodencoMusic（B站视频归档目录） */
    private fun openVideoFolder(): Boolean = openFolderIn(Environment.DIRECTORY_MOVIES)

    /** 用 DocumentsUI 打开公共目录（Music / Movie / Download）下的 PodencoMusic 子目录 */
    private fun openFolderIn(parent: String): Boolean = try {
        val uri = DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents",
            "primary:$parent/$FOLDER",
        )
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "vnd.android.document/directory")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        true
    } catch (e: ActivityNotFoundException) {
        false
    }

    override fun onDestroy() {
        // pendingBiliLogin 在 companion 里，不会跟着 Activity 走。真正退出
        // （isFinishing：任务被划掉、用户退出）时 onActivityResult 再也不会来，
        // 不清掉的话之后每次点网页登录都回 busy，直到进程重启；Dart 那边的
        // await 也会一直挂着。回一次 null 当作「用户放弃」。
        // 系统回收重建（isFinishing 为 false）不动：新实例还要靠它回包。
        if (isFinishing) {
            val pending = pendingBiliLogin
            pendingBiliLogin = null
            // 引擎这时也可能正在被拆掉，回包失败无所谓，别让它把 onDestroy 带崩
            try {
                pending?.success(null)
            } catch (_: Exception) {
            }
        }
        // shutdown 不打断正在跑的合流 / 归档，只是不再接新任务，线程做完自己退出。
        // 引擎是缓存的，做完后 post 回主线程的 result 依然送得到 Dart。
        ioExecutor.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "com.mint.podencomusic/storage"
        private const val BILI_LOGIN_CHANNEL = "com.mint.podencomusic/bili_login"
        private const val REQUEST_WRITE = 4001
        private const val REQUEST_NOTIFICATIONS = 4002
        private const val REQUEST_SHIZUKU = 4003
        private const val REQUEST_BILI_LOGIN = 4004
        private const val FOLDER = "PodencoMusic"

        /** OriginOS 原子随身听音源白名单的 settings key（system 表） */
        private const val VIVO_WHITELIST_KEY = "musicwidget_list_pkg_type_key"

        /**
         * 等网页登录页返回 Cookie 的通道结果。
         *
         * 放在 companion 而不是实例字段：登录页开着时 MainActivity 可能被系统回收
         * 重建，新实例才收得到 onActivityResult。audio_service 缓存了 Flutter
         * 引擎，这份 Result 在重建后依然有效，留在旧实例上就永远回不了包。
         */
        private var pendingBiliLogin: MethodChannel.Result? = null
    }
}
