package com.botspesa.app

import android.content.SharedPreferences

/**
 * Chi ha ancora il token unico (uguale per tutti) ne riceve uno personale, valido solo per questo dispositivo.
 * Avviene da solo all'apertura; se il server non lo supporta o non risponde, resta quello di prima.
 */
object MigrazioneToken {
    /** Da chiamare fuori dal thread principale, dopo MigrazioneIndirizzo. Ritorna true se il token è cambiato. */
    fun esegui(prefs: SharedPreferences): Boolean {
        val attuale = prefs.getString("api_token", "") ?: ""
        val userId = prefs.getInt("user_id", 0)
        if (attuale.isEmpty() || attuale.startsWith(ApiClient.PREFISSO_PERSONALE) || userId == 0) return false
        val nuovo = ApiClient.scambiaTokenPersonale(userId) ?: return false
        prefs.edit().putString("api_token", nuovo).apply()
        ApiClient.configure(prefs.getString("api_url", "") ?: "", nuovo)
        return true
    }
}
