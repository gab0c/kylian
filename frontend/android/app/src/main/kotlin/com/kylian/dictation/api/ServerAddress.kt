package com.kylian.dictation.api

import java.net.InetAddress
import java.net.URI
import java.net.URISyntaxException
import java.net.UnknownHostException

/**
 * Where the user's Kylian backend lives. Speech is sent here, so plain HTTP is accepted only for
 * addresses that stay on a private network; anything reachable on the internet must use HTTPS.
 */
data class ServerAddress(val url: String, val host: String, private val looksLocal: Boolean) {

    /**
     * Whether Android 17 asks for local network access before connecting. Names such as `laptop` or
     * a home domain only show where they lead once resolved, so this blocks on DNS.
     */
    fun isOnLocalNetwork(): Boolean = looksLocal || try {
        InetAddress.getAllByName(host.trim('[', ']')).any { isLocalNetworkHost(it.toUrlHost()) }
    } catch (_: UnknownHostException) {
        false
    }

    private fun InetAddress.toUrlHost() =
        hostAddress.orEmpty().substringBefore('%').let { if (':' in it) "[$it]" else it }

    enum class Problem { INVALID, INSECURE }

    class InvalidAddress(val problem: Problem) : Exception(problem.name)

    companion object {
        private val PRIVATE_SUFFIXES = listOf(".local", ".lan", ".home.arpa", ".internal", ".ts.net")
        private val LOCAL_NETWORK_SUFFIXES = listOf(".local", ".lan", ".home.arpa", ".internal")

        @Throws(InvalidAddress::class)
        fun parse(input: String): ServerAddress {
            val text = input.trim()
            if (text.isEmpty()) throw InvalidAddress(Problem.INVALID)
            val hasScheme = "://" in text
            val uri = parseUri(if (hasScheme) text else "http://$text")
            val host = uri.host?.lowercase() ?: throw InvalidAddress(Problem.INVALID)
            val isPrivate = isPrivateHost(host)
            val scheme = when {
                hasScheme -> uri.scheme.lowercase()
                // Tailscale serves HTTPS on its names; bare private addresses rarely have a certificate.
                isPrivate && !(host.endsWith(".ts.net") && uri.port == -1) -> "http"
                else -> "https"
            }
            if (scheme != "http" && scheme != "https") throw InvalidAddress(Problem.INVALID)
            if (uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null) {
                throw InvalidAddress(Problem.INVALID)
            }
            if (uri.port != -1 && uri.port !in 1..65_535) throw InvalidAddress(Problem.INVALID)
            if (scheme == "http" && !isPrivate) throw InvalidAddress(Problem.INSECURE)
            val port = if (uri.port == -1) "" else ":${uri.port}"
            return ServerAddress(
                url = "$scheme://$host$port${uri.rawPath.orEmpty().trimEnd('/')}",
                host = host,
                looksLocal = isLocalNetworkHost(host),
            )
        }

        private fun parseUri(text: String): URI = try {
            URI(text)
        } catch (_: URISyntaxException) {
            throw InvalidAddress(Problem.INVALID)
        }

        private fun isPrivateHost(host: String): Boolean {
            val ipv4 = ipv4(host)
            return when {
                ipv4 != null -> ipv4[0] == 127 || isTailnet(ipv4) || isLan(ipv4)
                host.startsWith("[") -> isLocalIpv6(host) || host == "[::1]"
                else -> '.' !in host || PRIVATE_SUFFIXES.any(host::endsWith)
            }
        }

        private fun isLocalNetworkHost(host: String): Boolean {
            val ipv4 = ipv4(host)
            return when {
                ipv4 != null -> isLan(ipv4)
                host.startsWith("[") -> isLocalIpv6(host) && !host.startsWith("[fd7a:115c:a1e0:")
                else -> LOCAL_NETWORK_SUFFIXES.any(host::endsWith)
            }
        }

        private fun ipv4(host: String): List<Int>? =
            host.split('.').map { it.toIntOrNull() ?: return null }
                .takeIf { parts -> parts.size == 4 && parts.all { it in 0..255 } }

        private fun isTailnet(ip: List<Int>) = ip[0] == 100 && ip[1] in 64..127

        private fun isLan(ip: List<Int>) = ip[0] == 10 ||
            (ip[0] == 172 && ip[1] in 16..31) ||
            (ip[0] == 192 && ip[1] == 168) ||
            (ip[0] == 169 && ip[1] == 254)

        private fun isLocalIpv6(host: String) =
            host.startsWith("[fc") || host.startsWith("[fd") || host.startsWith("[fe80:")
    }
}
