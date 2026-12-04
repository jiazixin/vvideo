package dev.vvideo.feature.settings

import dev.vvideo.data.settings.ConnectionPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class ConnectionAddressTest {
    @Test
    fun newConnectionDefaultsToHttpOnPort8080() {
        for (input in listOf("", "   ")) {
            assertEquals(ConnectionAddressParts(ConnectionScheme.Http, "", "8080"), parseConnectionAddress(input))
        }
    }

    @Test
    fun existingConnectionsKeepTheirSchemeHostAndExplicitPort() {
        val addresses = mapOf(
            "http://192.168.1.10:8080" to ConnectionAddressParts(ConnectionScheme.Http, "192.168.1.10", "8080"),
            "http://nas.local" to ConnectionAddressParts(ConnectionScheme.Http, "nas.local", ""),
            "https://nas.example:443" to ConnectionAddressParts(ConnectionScheme.Https, "nas.example", "443"),
            "https://nas.example" to ConnectionAddressParts(ConnectionScheme.Https, "nas.example", ""),
            "http://[::1]" to ConnectionAddressParts(ConnectionScheme.Http, "::1", ""),
            "https://[fd00::1]:9090" to ConnectionAddressParts(ConnectionScheme.Https, "fd00::1", "9090"),
        )
        for ((url, expected) in addresses) {
            val parts = parseConnectionAddress(url)
            assertEquals(url, expected, parts)
            assertEquals(url, ConnectionPolicy.canonical(formatConnectionAddress(parts.scheme, parts.host, parts.port)))
        }
    }

    @Test
    fun formattingTrimsFieldsAndAddsOnlyMissingIpv6Brackets() {
        val scheme = ConnectionScheme.Https
        assertEquals("", formatConnectionAddress(scheme, "  ", "8080"))
        assertEquals("https://nas.local", formatConnectionAddress(scheme, " nas.local ", "  "))
        for (host in listOf(" fd00::1 ", "[fd00::1]")) {
            val url = formatConnectionAddress(scheme, host, " 9090 ")
            assertEquals("https://[fd00::1]:9090", url)
            assertEquals(url, ConnectionPolicy.canonical(url))
        }
    }

    @Test
    fun malformedFieldsStillFailConnectionValidation() {
        for (port in listOf("nope", "0", "65536", "8080/")) {
            val url = formatConnectionAddress(ConnectionScheme.Http, "nas.local", port)
            assertThrows(port, Exception::class.java) { ConnectionPolicy.canonical(url) }
        }
        for (host in listOf("bad host", "nas.local/path", "nas.local:80", "user@nas.local", "[::1")) {
            val url = formatConnectionAddress(ConnectionScheme.Https, host, "")
            assertThrows(host, Exception::class.java) { ConnectionPolicy.canonical(url) }
        }
    }

    @Test
    fun pastingAServerRootReplacesAllThreeFields() {
        assertEquals(
            ConnectionAddressParts(ConnectionScheme.Https, "192.168.1.10", "9090"),
            splitPastedAddress(" https://192.168.1.10:9090/ "),
        )
        assertEquals(ConnectionAddressParts(ConnectionScheme.Http, "::1", ""), splitPastedAddress("HTTP://[::1]"))
        assertEquals(
            ConnectionAddressParts(ConnectionScheme.Https, "nas.local", ""),
            splitPastedAddress("https://nas.local"),
        )
    }

    @Test
    fun partialOrInvalidPastesStayEditable() {
        for (text in listOf(
            "nas.local", "https://", "ftp://nas.local", "http://nas.local/path", "http://nas.local//",
            "http://nas.local?x", "http://nas.local/#x", "https://user@nas.local", "https://nas.local:",
            "https://nas.local:abc", "http://nas.local:0", "http://nas.local:65536", "http://[::1",
        )) {
            assertNull(text, splitPastedAddress(text))
        }
    }
}
