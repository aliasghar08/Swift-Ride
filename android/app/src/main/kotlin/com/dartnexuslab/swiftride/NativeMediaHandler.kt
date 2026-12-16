package com.dartnexuslab.swiftride

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * OOM-safe native media picker using AndroidX PickVisualMedia and FileProvider
 * camera capture, with background-thread BitmapFactory.Options.inSampleSize
 * downsampling and EXIF orientation correction.
 */
class NativeMediaHandler(private val activity: ComponentActivity) :
    MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.dartnexuslab.swiftride/media"
    }

    private var pendingResult: MethodChannel.Result? = null
    private var pendingMaxDimension: Int = 1600
    private var pendingJpegQuality: Int = 85
    private var pendingCameraFile: File? = null
    private var pendingCameraUri: Uri? = null

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val pickMediaLauncher: ActivityResultLauncher<PickVisualMediaRequest> =
        activity.registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
            if (uri == null) {
                finishWithResult(null)
            } else {
                processUriInBackground(uri)
            }
        }

    private val takePictureLauncher: ActivityResultLauncher<Uri> =
        activity.registerForActivityResult(ActivityResultContracts.TakePicture()) { success ->
            val uri = pendingCameraUri
            if (!success || uri == null) {
                pendingCameraFile?.delete()
                pendingCameraFile = null
                pendingCameraUri = null
                finishWithResult(null)
            } else {
                processUriInBackground(uri, deleteSourceFileAfter = pendingCameraFile)
                pendingCameraFile = null
                pendingCameraUri = null
            }
        }

    fun attachChannel(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "getDurableDir") {
            result.success(activity.filesDir.absolutePath)
            return
        }
        if (call.method != "pickImage") {
            result.notImplemented()
            return
        }
        if (pendingResult != null) {
            result.error("ALREADY_ACTIVE", "A media picker request is already active.", null)
            return
        }

        val source = call.argument<String>("source") ?: "gallery"
        pendingMaxDimension = (call.argument<Number>("maxDimension")?.toInt() ?: 1600).coerceIn(256, 4096)
        pendingJpegQuality = (call.argument<Number>("jpegQuality")?.toInt() ?: 85).coerceIn(30, 100)
        pendingResult = result

        try {
            if (source == "camera") {
                val cameraFile = File(
                    activity.cacheDir,
                    "swiftride_cam_${System.currentTimeMillis()}.jpg"
                )
                val uri = FileProvider.getUriForFile(
                    activity,
                    "${activity.packageName}.fileprovider",
                    cameraFile
                )
                pendingCameraFile = cameraFile
                pendingCameraUri = uri
                takePictureLauncher.launch(uri)
            } else {
                pickMediaLauncher.launch(
                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                )
            }
        } catch (e: Exception) {
            pendingCameraFile?.delete()
            pendingCameraFile = null
            pendingCameraUri = null
            finishWithError("PICKER_ERROR", e.message ?: "Failed to launch media picker")
        }
    }

    private fun processUriInBackground(uri: Uri, deleteSourceFileAfter: File? = null) {
        val maxDim = pendingMaxDimension
        val quality = pendingJpegQuality
        ioExecutor.execute {
            try {
                val outPath = decodeDownsampleAndSave(uri, maxDim, quality)
                deleteSourceFileAfter?.delete()
                mainHandler.post { finishWithResult(outPath) }
            } catch (e: Exception) {
                deleteSourceFileAfter?.delete()
                mainHandler.post {
                    finishWithError("IMAGE_DECODE_ERROR", e.message ?: "Failed to process image")
                }
            }
        }
    }

    private fun decodeDownsampleAndSave(uri: Uri, maxDim: Int, quality: Int): String {
        val resolver = activity.contentResolver

        // 1. Read image bounds without allocating pixel memory
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, boundsOpts)
        }

        var inSampleSize = 1
        val rawWidth = boundsOpts.outWidth
        val rawHeight = boundsOpts.outHeight
        if (rawWidth > maxDim || rawHeight > maxDim) {
            val halfWidth = rawWidth / 2
            val halfHeight = rawHeight / 2
            while ((halfWidth / inSampleSize) >= maxDim && (halfHeight / inSampleSize) >= maxDim) {
                inSampleSize *= 2
            }
        }

        // 2. Decode downsampled bitmap
        val decodeOpts = BitmapFactory.Options().apply {
            this.inSampleSize = inSampleSize
            this.inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = resolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, decodeOpts)
        } ?: throw IllegalStateException("Unable to decode selected image")

        // 3. Read EXIF orientation
        var rotationDegrees = 0f
        try {
            resolver.openInputStream(uri)?.use { exifStream ->
                val exif = ExifInterface(exifStream)
                rotationDegrees = when (
                    exif.getAttributeInt(
                        ExifInterface.TAG_ORIENTATION,
                        ExifInterface.ORIENTATION_NORMAL
                    )
                ) {
                    ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                    ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                    ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                    else -> 0f
                }
            }
        } catch (_: Exception) {}

        // 4. Exact-fit scale & rotate if needed
        val currentMax = max(decoded.width, decoded.height)
        val scale = if (currentMax > maxDim) maxDim.toFloat() / currentMax.toFloat() else 1f
        val finalBitmap: Bitmap = if (rotationDegrees != 0f || scale < 1f) {
            val matrix = Matrix().apply {
                if (scale < 1f) postScale(scale, scale)
                if (rotationDegrees != 0f) postRotate(rotationDegrees)
            }
            val transformed = Bitmap.createBitmap(
                decoded,
                0,
                0,
                decoded.width,
                decoded.height,
                matrix,
                true
            )
            if (transformed !== decoded) {
                decoded.recycle()
            }
            transformed
        } else {
            decoded
        }

        // 5. Write compressed JPEG to app cacheDir
        val outFile = File(
            activity.cacheDir,
            "swiftride_media_${System.currentTimeMillis()}_${(finalBitmap.width).coerceAtLeast(1)}.jpg"
        )
        FileOutputStream(outFile).use { out ->
            finalBitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
        }
        finalBitmap.recycle()
        return outFile.absolutePath
    }

    private fun finishWithResult(path: String?) {
        val cb = pendingResult
        pendingResult = null
        cb?.success(path)
    }

    private fun finishWithError(code: String, message: String) {
        val cb = pendingResult
        pendingResult = null
        cb?.error(code, message, null)
    }
}
