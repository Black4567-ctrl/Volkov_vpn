package com.volkov.volkov_vpn

import java.util.concurrent.CopyOnWriteArraySet

/** Общее состояние между Activity и VPN-сервисом (оба живут в одном процессе). */
object VpnBridge {
    @Volatile
    var status: String = "disconnected"
        private set

    @Volatile
    var pendingConfig: String? = null

    @Volatile
    var pendingName: String = ""

    /** Адрес и порт сервера (только TCP-протоколы, только IP) для проверки из сервиса. */
    @Volatile
    var pendingProbeHost: String = ""

    @Volatile
    var pendingProbePort: Int = 0

    /** Имя сайта (SNI) для проверки TLS-рукопожатия с сервером. */
    @Volatile
    var pendingProbeSni: String = ""

    private val listeners = CopyOnWriteArraySet<(Map<String, Any?>) -> Unit>()

    fun addListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.add(listener)
    }

    fun removeListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.remove(listener)
    }

    fun setStatus(value: String) {
        status = value
        emit(mapOf("status" to value))
    }

    fun reportError(message: String) {
        emit(mapOf("error" to message))
    }

    /** Служебная заметка для журнала (не ошибка). */
    fun reportNote(message: String) {
        emit(mapOf("note" to message))
    }

    private fun emit(event: Map<String, Any?>) {
        for (listener in listeners) listener(event)
    }
}
