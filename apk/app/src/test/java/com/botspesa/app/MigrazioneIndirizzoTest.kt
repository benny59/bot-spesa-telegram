package com.botspesa.app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MigrazioneIndirizzoTest {
    @Test fun indirizziTailscaleDaMigrare() {
        assertTrue(MigrazioneIndirizzo.daMigrare("http://100.89.134.107:4568"))
        assertTrue(MigrazioneIndirizzo.daMigrare("https://100.64.0.1:4443"))
        assertTrue(MigrazioneIndirizzo.daMigrare("https://bennyspesa.duckdns.org:4443"))
        assertTrue(MigrazioneIndirizzo.daMigrare("http://bennyspesa.duckdns.org:4568/"))
    }

    @Test fun altriIndirizziRestanoCosiCom() {
        assertFalse(MigrazioneIndirizzo.daMigrare("https://bennyspesapub.duckdns.org:4443"))
        assertFalse(MigrazioneIndirizzo.daMigrare("http://192.168.8.15:4568"))
        assertFalse(MigrazioneIndirizzo.daMigrare("http://100.128.0.1:4568"))  // fuori da 100.64/10
        assertFalse(MigrazioneIndirizzo.daMigrare("http://10.0.2.2:4567"))
        assertFalse(MigrazioneIndirizzo.daMigrare(null))
        assertFalse(MigrazioneIndirizzo.daMigrare(""))
    }
}
