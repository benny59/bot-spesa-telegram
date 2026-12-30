package com.botspesa.app

data class SpesaItem(
    val id: Int,
    val nome: String,
    val gtin: String = "",
    val linkUrl: String = "",
    // scheda prodotto di un negozio online (lo stabilisce il server): non è un link Yuka, niente carota
    val linkNegozio: Boolean = false,
    val comprato: String,
    val userInitials: String,
    val buyerInitials: String,
    val hasFoto: Boolean = false,
    val telegramPhotoId: String? = null,
    val telegramPhotoFileName: String? = null,
    val telegramPhotoDate: String? = null,
    val gruppoId: Int = 0,
    val topicId: Int = 0,
    val nomeTopic: String = "",
    val nomeGruppo: String = "",
    val nomeContesto: String = "",
    val categoriaId: Int = 0,
    val categoriaNome: String = "",
    val categoriaEffimera: Boolean = false,
    val deleted: Boolean = false,
    val disponibile: Boolean = true,
    val oggi: Boolean = false,
    val creatoDa: Int = 0,
    // voce di Alexa: "libero" (di AX), "preso" (intestata a una persona), "" (non riguarda AX)
    val ax: String = ""
) {
    val isBought: Boolean get() = comprato.isNotEmpty()
    val isDeleted: Boolean get() = deleted
    val isUnavailable: Boolean get() = !disponibile
}
