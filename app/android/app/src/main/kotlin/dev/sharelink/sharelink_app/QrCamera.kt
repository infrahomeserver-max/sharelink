package dev.sharelink.sharelink_app

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.Image
import android.media.ImageReader
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.Surface
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

/**
 * Gives the app grey pictures from the camera on the back, one at a time and only when it asks. They
 * stay in memory: nothing is stored or sent. For one use, from [open] to [close].
 *
 * Everything runs on the main thread, so that nothing can happen in between.
 */
class QrCamera(private val activity: Activity) {
    private val main = Handler(Looper.getMainLooper())
    private var opening: MethodChannel.Result? = null
    private var waiting: MethodChannel.Result? = null
    private var device: CameraDevice? = null
    private var pictures: ImageReader? = null
    private var sensor = 0
    private var closed = false

    /** Answers once pictures arrive. The app must hold the permission already. */
    @SuppressLint("MissingPermission")
    fun open(result: MethodChannel.Result) {
        opening = result
        try {
            val manager = activity.getSystemService(CameraManager::class.java)
            val id = manager.cameraIdList.firstOrNull {
                val facing = manager.getCameraCharacteristics(it)[CameraCharacteristics.LENS_FACING]
                facing != CameraCharacteristics.LENS_FACING_FRONT
            } ?: throw IOException("this device has no camera on its back")
            val facts = manager.getCameraCharacteristics(id)
            sensor = facts[CameraCharacteristics.SENSOR_ORIENTATION] ?: 0
            val sizes = facts[CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP]
                ?.getOutputSizes(ImageFormat.YUV_420_888)?.toList().orEmpty()
            val size = choose(sizes) ?: throw IOException("the camera has no suitable format")
            val reader = ImageReader.newInstance(size.width, size.height, ImageFormat.YUV_420_888, 2)
            pictures = reader
            reader.setOnImageAvailableListener({ arrived(it) }, main)
            manager.openCamera(id, Device(reader), main)
        } catch (e: Exception) {
            // Android has many reasons, such as a camera that the owner's company has disabled.
            fail(e.message)
        }
    }

    /** Enough for a dense code, and small enough to read several in a second. */
    private fun choose(sizes: List<Size>): Size? {
        val area = { size: Size -> size.width * size.height }
        val small = sizes.filter { it.width <= 1280 && it.height <= 960 }
        return small.maxByOrNull(area) ?: sizes.filter { it.width <= 2000 && it.height <= 2000 }.minByOrNull(area)
    }

    private inner class Device(private val reader: ImageReader) : CameraDevice.StateCallback() {
        override fun onOpened(camera: CameraDevice) {
            // The user may have left the screen while it opened.
            if (closed) return camera.close()
            device = camera
            try {
                val outputs = listOf(OutputConfiguration(reader.surface))
                val type = SessionConfiguration.SESSION_REGULAR
                val session = Session(camera, reader)
                camera.createCaptureSession(SessionConfiguration(type, outputs, activity.mainExecutor, session))
            } catch (e: Exception) {
                fail(e.message)
            }
        }

        // Another app took the camera.
        override fun onDisconnected(camera: CameraDevice) {
            camera.close()
            close()
        }

        override fun onError(camera: CameraDevice, error: Int) {
            camera.close()
            fail("the camera does not work (error $error)")
        }
    }

    private inner class Session(
        private val camera: CameraDevice,
        private val reader: ImageReader,
    ) : CameraCaptureSession.StateCallback() {
        override fun onConfigured(session: CameraCaptureSession) {
            if (closed) return
            try {
                val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                request.addTarget(reader.surface)
                request[CaptureRequest.CONTROL_AF_MODE] = CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                session.setRepeatingRequest(request.build(), null, main)
                opening?.success(null)
                opening = null
            } catch (e: Exception) {
                fail(e.message)
            }
        }

        override fun onConfigureFailed(session: CameraCaptureSession) = fail(null)
    }

    /** Answers with the next picture, or with null once the camera is closed. */
    fun next(result: MethodChannel.Result) {
        if (closed || waiting != null) return result.success(null)
        waiting = result
    }

    private fun arrived(reader: ImageReader) {
        if (closed) return
        // Also those that nobody waits for, or the camera would stop.
        reader.acquireLatestImage()?.use { image ->
            val result = waiting ?: return
            waiting = null
            result.success(
                mapOf(
                    "grey" to grey(image),
                    "width" to image.width,
                    "height" to image.height,
                    "turns" to turns(),
                ),
            )
        }
    }

    /** The first plane is the brightness. Its rows can have extra bytes at the end. */
    private fun grey(image: Image): ByteArray {
        val plane = image.planes[0]
        val bytes = ByteArray(image.width * image.height)
        for (row in 0 until image.height) {
            plane.buffer.position(row * plane.rowStride)
            plane.buffer.get(bytes, row * image.width, image.width)
        }
        return bytes
    }

    /** Quarter turns to the right, until the picture is upright on the screen. */
    private fun turns(): Int {
        @Suppress("DEPRECATION")
        val screen = when (activity.windowManager.defaultDisplay.rotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        return (sensor - screen + 360) % 360 / 90
    }

    private fun fail(why: String?) {
        opening?.error("camera", why ?: "the camera could not be opened", null)
        opening = null
        close()
    }

    fun close() {
        if (closed) return
        closed = true
        device?.close()
        device = null
        pictures?.close()
        pictures = null
        opening?.error("camera", "the camera was closed", null)
        opening = null
        waiting?.success(null)
        waiting = null
    }
}
