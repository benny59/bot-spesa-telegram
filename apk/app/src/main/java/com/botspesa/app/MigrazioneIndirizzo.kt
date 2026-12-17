package com.botspesa.app

import android.content.SharedPreferences

/**
 * Chi aveva configurato l'indirizzo Tailscale (IP 100.x o nome "bennyspesa") passa da solo al nome pubblico,
 * che si apre da qualsiasi rete. Il passaggio avviene solo se il nuovo indirizzo risponde con lo stesso token:
 * altrimenti resta quello vecchio e non si rompe nulla.
 */
object MigrazioneIndirizzo {
    const val NUOVO = "https://bennyspesapub.duckdns.org:4443"

    private val IP_TAILSCALE = Regex("""^https?://100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}(:\d+)?(/.*)?$""", RegexOption.IGNORE_CASE)
    private val NOME_TAILSCALE = Regex("""^https?://bennyspesa\.duckdns\.org(:\d+)?(/.*)?$""", RegexOption.IGNORE_CASE)

    /** Vero se l'indirizzo è quello Tailscale (100.64.0.0/10 oppure il nome senza "pub"). */
    fun daMigrare(url: String?): Boolean {
        val u = url?.trim().orEmpty()
        return IP_TAILSCALE.matches(u) || NOME_TAILSCALE.matches(u)
    }

    /**
     * Da chiamare fuori dal thread principale. Ritorna true se l'indirizzo è stato cambiato
     * (e ApiClient è già configurato con quello nuovo).
     */
    fun esegui(prefs: SharedPreferences): Boolean {
        val attuale = prefs.getString("api_url", null)
        if (!daMigrare(attuale)) return false
        val token = prefs.getString("api_token", "") ?: ""
        if (!ApiClient.pingA(NUOVO, token)) return false
        prefs.edit().putString("api_url", NUOVO).apply()
        ApiClient.configure(NUOVO, token)
        return true
    }
}
