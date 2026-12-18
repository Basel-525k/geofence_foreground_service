package com.f2fk.geofence_foreground_service_example

import com.f2fk.geofence_foreground_service.GeofenceHostApi
import io.flutter.plugin.common.BinaryMessenger
import java.nio.ByteBuffer

/**
 * Calls a [GeofenceHostApi] the way the Dart side does: arguments and replies are encoded with
 * pigeon's codec and go through the handlers pigeon registers, so error codes and the encoding of
 * error details are tested too.
 *
 * Details the codec cannot encode make the reply throw on the thread that answers, which crashes
 * the test instead of returning an answer.
 */
class HostApiClient(api: GeofenceHostApi) {
    private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()

    private val messenger = object : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) {}

        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}

        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            if (handler == null) handlers.remove(channel) else handlers[channel] = handler
        }
    }

    init {
        GeofenceHostApi.setUp(messenger, api)
    }

    /**
     * Sends [method] with pigeon's argument list. Main thread only. [answer] receives `ok:<value>`
     * or `error:<code>`.
     */
    fun send(method: String, arguments: List<Any?>?, answer: (String) -> Unit) {
        val handler = handlers["$CHANNEL_PREFIX$method"] ?: error("No handler for $method")
        val codec = GeofenceHostApi.codec
        val message = codec.encodeMessage(arguments)?.also { it.rewind() }
        handler.onMessage(message) { reply ->
            val decoded = reply?.let {
                it.rewind()
                codec.decodeMessage(it)
            } as List<*>?
            answer(
                when (decoded?.size) {
                    1 -> "ok:${decoded[0]}"
                    3 -> "error:${decoded[0]}"
                    else -> "malformed reply: $decoded"
                }
            )
        }
    }

    private companion object {
        const val CHANNEL_PREFIX = "dev.flutter.pigeon.geofence_foreground_service.GeofenceHostApi."
    }
}
