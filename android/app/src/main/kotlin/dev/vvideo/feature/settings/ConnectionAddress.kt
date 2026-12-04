package dev.vvideo.feature.settings

import dev.vvideo.data.settings.ConnectionPolicy
import java.net.URI
import java.net.URISyntaxException

internal enum class ConnectionScheme(val prefix: String) {
    Http("http://"),
    Https("https://"),
}

internal data class ConnectionAddressParts(val scheme: ConnectionScheme, val host: String, val port: String)

internal fun parseConnectionAddress(url: String): ConnectionAddressParts {
    if (url.isBlank()) return ConnectionAddressParts(ConnectionScheme.Http, "", "8080")
    val uri = try {
        URI(url.trim())
    } catch (_: URISyntaxException) {
        // Keep a malformed stored address editable.
        return ConnectionAddressParts(ConnectionScheme.Http, url, "")
    }
    val scheme = if (uri.scheme.equals("https", ignoreCase = true)) ConnectionScheme.Https else ConnectionScheme.Http
    val host = uri.host?.removeSurrounding("[", "]") ?: url
    return ConnectionAddressParts(scheme, host, uri.port.takeIf { it > 0 }?.toString().orEmpty())
}

internal fun formatConnectionAddress(scheme: ConnectionScheme, host: String, port: String): String {
    val trimmedHost = host.trim()
    val trimmedPort = port.trim()
    // A slash or embedded port would be reinterpreted as part of the URL structure.
    if (trimmedHost.isEmpty() || '/' in trimmedHost || '/' in trimmedPort) return ""
    val formattedHost = when {
        trimmedHost.startsWith('[') && trimmedHost.endsWith(']') -> trimmedHost
        trimmedHost.count { it == ':' } > 1 -> "[$trimmedHost]"
        ':' in trimmedHost -> return ""
        else -> trimmedHost
    }
    val base = scheme.prefix + formattedHost
    return if (trimmedPort.isEmpty()) base else "$base:$trimmedPort"
}

internal fun splitPastedAddress(text: String): ConnectionAddressParts? {
    val url = text.trim()
    val scheme = ConnectionScheme.entries.firstOrNull { url.startsWith(it.prefix, ignoreCase = true) } ?: return null
    val authority = url.substring(scheme.prefix.length).removeSuffix("/")
    if ('/' in authority || authority.endsWith(':')) return null
    val canonical = try {
        ConnectionPolicy.canonical(url)
    } catch (_: IllegalArgumentException) {
        return null
    } catch (_: URISyntaxException) {
        return null
    }
    return parseConnectionAddress(canonical)
}
