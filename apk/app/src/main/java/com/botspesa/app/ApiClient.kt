package com.botspesa.app

import android.content.Context
import coil.ImageLoader
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit

object ApiClient {

    private val gson = Gson()
    private val JSON_TYPE = "application/json; charset=utf-8".toMediaType()
    private val http = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(10, TimeUnit.SECONDS)
        .build()

    private var baseUrl = "http://10.0.2.2:4567"
    private var token = ""

    private val ogTitleRegex = Regex("<meta[^>]+property=[\"']og:title[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>", RegexOption.IGNORE_CASE)
    private val ogImageRegex = Regex("<meta[^>]+property=[\"']og:image(?:[^\"']*)?[\"'][^>]+content=[\"']([^\"']+)[\"'][^>]*>", RegexOption.IGNORE_CASE)
    private val titleRegex = Regex("<title[^>]*>(.*?)</title>", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))

    fun configure(url: String, tok: String) {
        baseUrl = url.trimEnd('/')
        token = tok
    }

    private fun Request.Builder.auth(): Request.Builder = apply {
        if (token.isNotEmpty()) header("Authorization", "Bearer $token")
    }

    fun ping(): Boolean {
        val req = Request.Builder().url("$baseUrl/ping").auth().build()
        return runCatching { http.newCall(req).execute().use { it.isSuccessful } }.getOrDefault(false)
    }

    /** Prova un indirizzo qualsiasi (senza cambiare quello in uso) con il token dato. */
    fun pingA(url: String, tok: String): Boolean {
        val req = Request.Builder().url("${url.trimEnd('/')}/ping")
            .apply { if (tok.isNotEmpty()) header("Authorization", "Bearer $tok") }.build()
        return runCatching { http.newCall(req).execute().use { it.isSuccessful } }.getOrDefault(false)
    }

    fun getGruppi(): List<Map<String, Any>> {
        val req = Request.Builder().url("$baseUrl/gruppi").auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        return gson.fromJson(body, type)
    }

    fun getLista(gruppoId: Int, topicId: Int = 0, userId: Int = 0): List<SpesaItem> {
        val req = Request.Builder()
            .url("$baseUrl/lista?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .auth()
            .build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        return parseItems(body)
    }

    fun getCategorie(gruppoId: Int, topicId: Int, userId: Int = 0): List<CategoriaItem> {
        val req = Request.Builder()
            .url("$baseUrl/categorie?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .auth()
            .build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw
            .map { item ->
                val effimera = item["effimera"] as? Boolean ?: false
                CategoriaItem(
                    id = (item["id"] as? Double)?.toInt() ?: 0,
                    nome = item["nome"] as? String ?: "",
                    effimera = effimera
                )
            }
    }

    fun getMiei(userId: Int): List<SpesaItem> {
        val req = Request.Builder().url("$baseUrl/lista/miei?user_id=$userId").auth().build()
        return parseItems(http.newCall(req).execute().use { it.body!!.string() })
    }

    fun getOggi(userId: Int): List<SpesaItem> {
        val req = Request.Builder().url("$baseUrl/lista/oggi?user_id=$userId").auth().build()
        return parseItems(http.newCall(req).execute().use { it.body!!.string() })
    }

    fun getTutti(userId: Int): List<SpesaItem> {
        val req = Request.Builder().url("$baseUrl/lista/tutti?user_id=$userId").auth().build()
        return parseItems(http.newCall(req).execute().use { it.body!!.string() })
    }

    data class ConteggiListe(val tutti: Int, val miei: Int, val oggi: Int = 0, val liste: Map<String, Int> = emptyMap())

    data class CategoriaItem(val id: Int, val nome: String, val effimera: Boolean = false)

    data class RecipePreview(
        val title: String,
        val servings: String,
        val servingUnit: String,
        val ingredients: List<String>,
        val sourceUrl: String
    )

    data class ProductPreview(
        val barcode: String,
        val name: String,
        val brand: String,
        val quantity: String,
        val imageUrl: String,
        val manufacturingPlaces: String,
        val nutriscoreGrade: String,
        val novaGroup: Int?,
        val additives: List<String>,
        val allergens: List<String>,
        val ingredientsText: String,
        val completeness: Double?,
        val energyKcal100g: Double?,
        val sugars100g: Double?,
        val saturatedFat100g: Double?,
        val salt100g: Double?,
        val sourceUrl: String
    ) {
        val displayName: String
            get() = listOf(name, brand, quantity)
                .filter { it.isNotBlank() }
                .distinctBy { it.lowercase() }
                .joinToString(" ")

        val openFoodUrl: String
            get() = sourceUrl.ifBlank { "https://world.openfoodfacts.org/product/$barcode" }
    }

    data class CatalogProduct(
        val gtin: String,
        val description: String,
        val yukaUrl: String,
        val yukaSource: String,
        val inList: Boolean,
        val itemId: Int?,        // articolo attivo in lista con questo GTIN (per toglierlo)
        val hasCard: Boolean,    // esiste una scheda OpenFood con dati
        val name: String,        // nome con cui entra in lista (preferito dell'utente > archivio del gruppo > descrizione)
        val categoryId: Int?,
        val categoryName: String,
        val categoryEphemeral: Boolean,
        val favorite: Boolean    // è tra i preferiti dell'utente: la stella precede la descrizione
    )

    fun getConteggiListe(userId: Int): ConteggiListe {
        val req = Request.Builder().url("$baseUrl/lista/conteggi?user_id=$userId").auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        val raw: Map<String, Any> = gson.fromJson(body, object : TypeToken<Map<String, Any>>() {}.type)
        return ConteggiListe(
            tutti = (raw["tutti"] as? Double)?.toInt() ?: 0,
            miei = (raw["miei"] as? Double)?.toInt() ?: 0,
            oggi = (raw["oggi"] as? Double)?.toInt() ?: 0,
            liste = (raw["liste"] as? Map<*, *>)?.entries
                ?.associate { it.key.toString() to ((it.value as? Double)?.toInt() ?: 0) }
                ?: emptyMap()
        )
    }

    fun getProductPreview(barcode: String, forceRefresh: Boolean = false): ProductPreview? {
        val cleanBarcode = barcode.filter(Char::isDigit)
        val suffix = if (forceRefresh) "?force_refresh=true" else ""
        val req = Request.Builder()
            .url("$baseUrl/prodotti/$cleanBarcode/anteprima$suffix")
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            if (!response.isSuccessful) return@use null
            val raw: Map<String, Any?> = gson.fromJson(
                response.body?.string().orEmpty(),
                object : TypeToken<Map<String, Any?>>() {}.type
            )
            ProductPreview(
                barcode = raw["barcode"] as? String ?: cleanBarcode,
                name = raw["name"] as? String ?: return@use null,
                brand = raw["brand"] as? String ?: "",
                quantity = raw["quantity"] as? String ?: "",
                imageUrl = raw["image_url"] as? String ?: "",
                manufacturingPlaces = raw["manufacturing_places"] as? String ?: "",
                nutriscoreGrade = raw["nutriscore_grade"] as? String ?: "",
                novaGroup = (raw["nova_group"] as? Double)?.toInt(),
                additives = (raw["additives"] as? List<*>)?.filterIsInstance<String>().orEmpty(),
                allergens = (raw["allergens"] as? List<*>)?.filterIsInstance<String>().orEmpty(),
                ingredientsText = raw["ingredients_text"] as? String ?: "",
                completeness = raw["completeness"] as? Double,
                energyKcal100g = raw["energy_kcal_100g"] as? Double,
                sugars100g = raw["sugars_100g"] as? Double,
                saturatedFat100g = raw["saturated_fat_100g"] as? Double,
                salt100g = raw["salt_100g"] as? Double,
                sourceUrl = raw["source_url"] as? String ?: ""
            )
        }
    }

    fun searchProducts(
        query: String,
        userId: Int,
        gruppoId: Int,
        topicId: Int
    ): List<CatalogProduct> {
        val url = "$baseUrl/prodotti".toHttpUrl().newBuilder()
            .addQueryParameter("query", query)
            .addQueryParameter("user_id", userId.toString())
            .addQueryParameter("gruppo_id", gruppoId.toString())
            .addQueryParameter("topic_id", topicId.toString())
            .build()
        val req = Request.Builder().url(url).auth().build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val raw: List<Map<String, Any?>> = gson.fromJson(
                body,
                object : TypeToken<List<Map<String, Any?>>>() {}.type
            )
            raw.map { product ->
                CatalogProduct(
                    gtin = product["gtin"] as? String ?: "",
                    description = product["descrizione"] as? String ?: "",
                    yukaUrl = product["yuka_url"] as? String ?: "",
                    yukaSource = product["yuka_source"] as? String ?: "",
                    inList = product["in_lista"] as? Boolean ?: false,
                    itemId = (product["item_id"] as? Double)?.toInt(),
                    hasCard = product["ha_scheda"] as? Boolean ?: false,
                    name = (product["nome"] as? String).orEmpty().ifBlank { product["descrizione"] as? String ?: "" },
                    categoryId = (product["categoria_id"] as? Double)?.toInt(),
                    categoryName = product["categoria_nome"] as? String ?: "",
                    categoryEphemeral = product["categoria_effimera"] as? Boolean ?: false,
                    favorite = product["preferito"] as? Boolean ?: false
                )
            }
        }
    }

    private fun parseItems(body: String): List<SpesaItem> {
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw.map { item ->
            val nomeRaw = item["nome"] as? String ?: ""
            val linkRaw = item["link_url"] as? String ?: ""
            val decoded = decodeLinkFromNome(nomeRaw, linkRaw)
            val parsedCategoria = parseTemporaryCategoryFromNome(decoded.first, item["categoria_nome"] as? String ?: "")
            val categoriaId = (item["categoria_id"] as? Double)?.toInt() ?: 0
            val categoriaEffimera = categoriaId == 0 && parsedCategoria.second.isNotBlank()
            val deletedValue = item["deleted"]
            val deleted = when (deletedValue) {
                is Boolean -> deletedValue
                is Double -> deletedValue.toInt() == 1
                is String -> deletedValue == "1" || deletedValue.equals("true", ignoreCase = true)
                else -> false
            }
            val disponibileValue = item["disponibile"]
            val disponibile = when (disponibileValue) {
                is Boolean -> disponibileValue
                is Double -> disponibileValue.toInt() != 0
                is String -> disponibileValue.equals("true", ignoreCase = true) || disponibileValue == "1"
                else -> true
            }
            val oggi = when (val oggiValue = item["oggi"]) {
                is Boolean -> oggiValue
                is Double -> oggiValue.toInt() != 0
                is String -> oggiValue.equals("true", ignoreCase = true) || oggiValue == "1"
                else -> false
            }
            SpesaItem(
                id           = (item["id"] as Double).toInt(),
                nome         = parsedCategoria.first,
                gtin         = item["gtin"] as? String ?: "",
                linkUrl      = decoded.second,
                linkNegozio  = item["link_negozio"] as? Boolean ?: false,
                comprato     = item["comprato"] as? String ?: "",
                userInitials = item["user_initials"] as? String ?: "",
                buyerInitials = item["buyer_initials"] as? String ?: "",
                hasFoto      = item["has_foto"] as? Boolean ?: false,
                telegramPhotoId = item["picture_id"] as? String,
                telegramPhotoFileName = item["picture_file_name"] as? String,
                telegramPhotoDate = item["picture_date"] as? String,
                gruppoId     = (item["gruppo_id"] as? Double)?.toInt() ?: 0,
                topicId      = (item["topic_id"] as? Double)?.toInt() ?: 0,
                nomeTopic    = item["nome_topic"] as? String ?: "",
                nomeGruppo   = item["nome_gruppo"] as? String ?: "",
                nomeContesto = item["nome_contesto"] as? String ?: "",
                categoriaId  = categoriaId,
                categoriaNome = parsedCategoria.second,
                categoriaEffimera = categoriaEffimera,
                deleted      = deleted,
                disponibile  = disponibile,
                oggi         = oggi,
                creatoDa     = (item["creato_da"] as? Double)?.toInt() ?: 0,
                ax           = item["ax"] as? String ?: ""
            )
        }
    }

    private fun parseTemporaryCategoryFromNome(nome: String, categoriaNome: String): Pair<String, String> {
        val trimmedNome = nome.trim()
        if (trimmedNome.isEmpty()) return Pair(trimmedNome, categoriaNome)

        val raw = trimmedNome.split("&", limit = 2)
        if (raw.size != 2) return Pair(trimmedNome, categoriaNome)

        val nomePulito = raw[0].trim()
        val categoria = raw[1].trim()
        if (nomePulito.isEmpty() || categoria.isEmpty()) return Pair(trimmedNome, categoriaNome)

        return Pair(nomePulito, categoria)
    }

    private fun decodeLinkFromNome(nomeRaw: String, linkRaw: String): Pair<String, String> {
        val marker = "[YUKA_LINK]"
        val split = nomeRaw.split(marker, limit = 2)
        if (split.size == 2) {
            val nome = split[0].trim().ifEmpty { "Prodotto Yuka" }
            val link = split[1].trim()
            return Pair(nome, if (link.isNotEmpty()) link else linkRaw)
        }

        if (linkRaw.isNotBlank()) return Pair(nomeRaw, linkRaw)

        val regex = Regex("https?://\\S+")
        val match = regex.find(nomeRaw)
        return if (match != null) {
            val link = match.value.trim()
            val nome = nomeRaw.replace(link, "").trim().ifEmpty { "Prodotto Yuka" }
            Pair(nome, link)
        } else {
            Pair(nomeRaw, "")
        }
    }

    fun addItem(
        gruppoId: Int,
        topicId: Int,
        nome: String,
        userId: Int,
        linkUrl: String? = null,
        gtin: String? = null,
        splitItems: Boolean = true,
        categoriaId: Int? = null,
        telegramPhotoId: String? = null,
        telegramPhotoFileName: String? = null
    ): List<Int> {
        val payloadMap = mutableMapOf<String, Any>(
            "gruppo_id" to gruppoId,
            "topic_id"  to topicId,
            "nome"      to nome,
            "user_id"   to userId,
            "split_items" to splitItems
        )
        val linkPulito = linkUrl?.trim().orEmpty()
        if (linkPulito.isNotEmpty()) {
            payloadMap["link_url"] = linkPulito
        }
        val gtinPulito = gtin?.filter(Char::isDigit).orEmpty()
        if (gtinPulito.isNotEmpty()) {
            payloadMap["gtin"] = gtinPulito
        }
        if (categoriaId != null && categoriaId > 0) {
            payloadMap["categoria_id"] = categoriaId
        }
        val photoId = telegramPhotoId?.trim().orEmpty()
        val photoFileName = telegramPhotoFileName?.trim().orEmpty()
        if (photoId.isNotEmpty() && photoFileName.isNotEmpty()) {
            payloadMap["picture_id"] = photoId
            payloadMap["picture_file_name"] = photoFileName
        }
        val payload = gson.toJson(payloadMap)
        val req = Request.Builder()
            .url("$baseUrl/lista")
            .post(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val result: Map<String, Any> = gson.fromJson(body, object : TypeToken<Map<String, Any>>() {}.type)
            (result["item_ids"] as? List<*>)
                ?.mapNotNull { (it as? Double)?.toInt() }
                .orEmpty()
        }
    }

    fun getRecipePreview(url: String): RecipePreview {
        val payload = gson.toJson(mapOf("url" to url))
        val req = Request.Builder()
            .url("$baseUrl/import/recipe/preview")
            .post(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val raw: Map<String, Any?> = gson.fromJson(
                body,
                object : TypeToken<Map<String, Any?>>() {}.type
            )
            RecipePreview(
                title = raw["title"] as? String ?: throw Exception("Titolo ricetta mancante"),
                servings = raw["servings"]?.toString()?.removeSuffix(".0").orEmpty(),
                servingUnit = raw["serving_unit"] as? String ?: "",
                ingredients = (raw["ingredients"] as? List<*>)?.filterIsInstance<String>().orEmpty(),
                sourceUrl = raw["source_url"] as? String ?: url
            ).also {
                if (it.ingredients.isEmpty()) throw Exception("Ingredienti ricetta mancanti")
            }
        }
    }

    fun addRecipeItems(
        gruppoId: Int,
        topicId: Int,
        userId: Int,
        ingredients: List<String>,
        categoryName: String
    ): List<Int> {
        val payload = gson.toJson(mapOf(
            "gruppo_id" to gruppoId,
            "topic_id" to topicId,
            "user_id" to userId,
            "items" to ingredients,
            "categoria_effimera" to categoryName,
            "split_items" to false
        ))
        val req = Request.Builder()
            .url("$baseUrl/lista")
            .post(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val result: Map<String, Any> = gson.fromJson(body, object : TypeToken<Map<String, Any>>() {}.type)
            (result["item_ids"] as? List<*>)
                ?.mapNotNull { (it as? Double)?.toInt() }
                .orEmpty()
        }
    }

    fun associateProduct(itemId: Int, gruppoId: Int, userId: Int, gtin: String): Boolean {
        val payload = gson.toJson(mapOf(
            "gruppo_id" to gruppoId,
            "user_id" to userId,
            "gtin" to gtin.filter(Char::isDigit)
        )).toRequestBody(JSON_TYPE)
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/prodotto")
            .patch(payload)
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    data class Modello(
        val id: Int,
        val nome: String,
        val items: List<String>,
        val creatoDa: Int = 0
    )

    fun getModelli(gruppoId: Int, topicId: Int, userId: Int): List<Modello> {
        val req = Request.Builder()
            .url("$baseUrl/modelli?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val raw: List<Map<String, Any>> = gson.fromJson(body, object : TypeToken<List<Map<String, Any>>>() {}.type)
            raw.map { row ->
                Modello(
                    id = (row["id"] as? Double)?.toInt() ?: 0,
                    nome = row["nome"] as? String ?: "",
                    items = (row["items"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList(),
                    creatoDa = (row["creato_da"] as? Double)?.toInt() ?: 0
                )
            }
        }
    }

    fun createModello(gruppoId: Int, topicId: Int, userId: Int, nome: String, items: List<String>): Boolean {
        val payload = gson.toJson(mapOf(
            "gruppo_id" to gruppoId,
            "topic_id" to topicId,
            "user_id" to userId,
            "nome" to nome,
            "items" to items
        ))
        val req = Request.Builder()
            .url("$baseUrl/modelli")
            .post(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            response.isSuccessful
        }
    }

    fun updateModello(modelloId: Int, userId: Int, nome: String, items: List<String>): Boolean {
        val payload = gson.toJson(mapOf(
            "user_id" to userId,
            "nome" to nome,
            "items" to items
        ))
        val req = Request.Builder()
            .url("$baseUrl/modelli/$modelloId")
            .put(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response -> response.isSuccessful }
    }

    fun deleteModello(modelloId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/modelli/$modelloId?user_id=$userId")
            .delete()
            .auth()
            .build()
        return http.newCall(req).execute().use { response -> response.isSuccessful }
    }

    fun richiamaModello(modelloId: Int, gruppoId: Int, topicId: Int, userId: Int): List<Int> {
        val payload = gson.toJson(mapOf(
            "gruppo_id" to gruppoId,
            "topic_id" to topicId,
            "user_id" to userId
        ))
        val req = Request.Builder()
            .url("$baseUrl/modelli/$modelloId/richiama")
            .post(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val result: Map<String, Any> = gson.fromJson(body, object : TypeToken<Map<String, Any>>() {}.type)
            (result["ids"] as? List<*>)?.mapNotNull { (it as? Double)?.toInt() } ?: emptyList()
        }
    }

    fun backupPreferiti(userId: Int, backup: FavoriteBackup): String {
        val payload = gson.toJson(mapOf("user_id" to userId, "backup" to backup))
        val req = Request.Builder()
            .url("$baseUrl/utente/config/preferiti")
            .put(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            val result: Map<String, Any> = gson.fromJson(body, object : TypeToken<Map<String, Any>>() {}.type)
            result["last_backup_at"] as? String ?: backup.lastBackupAt
        }
    }

    fun getBackupPreferiti(userId: Int): FavoriteBackup {
        val req = Request.Builder()
            .url("$baseUrl/utente/config/preferiti?user_id=$userId")
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            if (!response.isSuccessful) throw Exception("Server ${response.code}: $body")
            gson.fromJson(body, FavoriteBackup::class.java)
        }
    }

    fun resolveSharedProductTitle(url: String): String? {
        val cleanUrl = url.trim()
        if (cleanUrl.isEmpty()) return null

        val req = Request.Builder()
            .url(cleanUrl)
            .header("User-Agent", "Mozilla/5.0 (Linux; Android 14) BotSpesa/1.0")
            .get()
            .build()

        return runCatching {
            http.newCall(req).execute().use { response ->
                if (!response.isSuccessful) return@use null
                val html = response.body?.string().orEmpty().take(600_000)
                val og = ogTitleRegex.find(html)?.groupValues?.getOrNull(1)?.trim()
                val title = titleRegex.find(html)?.groupValues?.getOrNull(1)?.trim()
                sanitizeResolvedTitle(og ?: title)
            }
        }.getOrNull()
    }

    data class SharedProductPreview(
        val title: String,
        val imageUrl: String?
    )

    fun resolveSharedProductPreview(url: String): SharedProductPreview? {
        val cleanUrl = url.trim()
        if (cleanUrl.isEmpty()) return null

        val req = Request.Builder()
            .url(cleanUrl)
            .header("User-Agent", "Mozilla/5.0 (Linux; Android 14) BotSpesa/1.0")
            .get()
            .build()

        return runCatching {
            http.newCall(req).execute().use { response ->
                if (!response.isSuccessful) return@use null
                val html = response.body?.string().orEmpty().take(600_000)
                val ogTitle = ogTitleRegex.find(html)?.groupValues?.getOrNull(1)?.trim()
                val title = titleRegex.find(html)?.groupValues?.getOrNull(1)?.trim()
                val resolvedTitle = sanitizeResolvedTitle(ogTitle ?: title) ?: return@use null
                // l'URL arriva con le entità HTML (&#x27;, &amp;): senza decodifica Yuka non restituisce l'immagine
                val image = ogImageRegex.find(html)?.groupValues?.getOrNull(1)?.trim().orEmpty()
                    .let { androidx.core.text.HtmlCompat.fromHtml(it, androidx.core.text.HtmlCompat.FROM_HTML_MODE_LEGACY).toString() }
                SharedProductPreview(
                    title = resolvedTitle,
                    imageUrl = image.takeIf { it.isNotEmpty() }
                )
            }
        }.getOrNull()
    }

    private fun sanitizeResolvedTitle(raw: String?): String? {
        val value = raw?.trim().orEmpty()
        if (value.isEmpty()) return null

        // entità HTML di ogni forma (&#x27;, &#39;, &amp;, ...): Yuka scrive l'apostrofo come &#x27;
        val cleaned = androidx.core.text.HtmlCompat.fromHtml(value, androidx.core.text.HtmlCompat.FROM_HTML_MODE_LEGACY).toString()
            .replace(Regex("\\s+"), " ")
            .replace(Regex("\\s*[|•-]\\s*Yuka.*$", RegexOption.IGNORE_CASE), "")
            .trim()

        return cleaned.takeIf { it.length >= 3 }
    }

    /** Porta l'articolo allo stato voluto. Ritorna le iniziali di chi l'aveva già preso, se era un altro. */
    fun toggleItem(gruppoId: Int, itemId: Int, userId: Int, comprato: Boolean): String? {
        val payload = gson.toJson(mapOf("gruppo_id" to gruppoId, "user_id" to userId, "comprato" to comprato))
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/toggle")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        val map: Map<String, Any> = gson.fromJson(body, object : TypeToken<Map<String, Any>>() {}.type)
        return map["gia_preso"] as? String
    }

    /** Voce di Alexa: prendi = intestala a me, altrimenti restituiscila ad AX. Ritorna le iniziali di chi l'aveva già presa. */
    fun cambiaAutore(gruppoId: Int, itemId: Int, userId: Int, prendi: Boolean): String? {
        val payload = gson.toJson(mapOf("gruppo_id" to gruppoId, "user_id" to userId, "prendi" to prendi))
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/autore")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { risposta ->
            check(risposta.isSuccessful) { "HTTP ${risposta.code}" }
            val map: Map<String, Any> = gson.fromJson(risposta.body!!.string(), object : TypeToken<Map<String, Any>>() {}.type)
            map["gia_preso"] as? String
        }
    }

    fun deleteItem(gruppoId: Int, itemId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId?gruppo_id=$gruppoId&user_id=$userId")
            .delete()
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun removeItem(gruppoId: Int, itemId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/rimuovi?gruppo_id=$gruppoId&user_id=$userId")
            .delete()
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun restoreItem(gruppoId: Int, itemId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/restore?gruppo_id=$gruppoId&user_id=$userId")
            .post("".toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun setDisponibile(gruppoId: Int, itemId: Int, userId: Int, disponibile: Boolean): Boolean {
        val payload = gson.toJson(mapOf(
            "gruppo_id" to gruppoId,
            "user_id" to userId,
            "disponibile" to disponibile
        ))
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/disponibile")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun setOggi(gruppoId: Int, itemId: Int, userId: Int, oggi: Boolean): Boolean {
        val payload = gson.toJson(mapOf(
            "gruppo_id" to gruppoId,
            "user_id" to userId,
            "oggi" to oggi
        ))
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/oggi")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun updateItem(itemId: Int, nome: String, userId: Int, categoriaId: Int? = null): Boolean {
        val payloadMap = mutableMapOf<String, Any>("nome" to nome, "user_id" to userId)
        if (categoriaId != null) {
            payloadMap["categoria_id"] = categoriaId
        }
        val payload = gson.toJson(payloadMap)
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun moveItem(itemId: Int, gruppoId: Int, topicId: Int, userId: Int): Boolean {
        val payload = gson.toJson(mapOf("gruppo_id" to gruppoId, "topic_id" to topicId, "user_id" to userId))
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/topic")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    // Unione di due articoli doppi della stessa lista. anteprima = true: il server restituisce solo il risultato previsto.
    data class UnioneRisultato(val nome: String, val gtin: String, val linkUrl: String, val foto: Boolean, val hasCategoria: Boolean)

    fun unisciArticoli(gruppoId: Int, userId: Int, ids: List<Int>, nome: String? = null, anteprima: Boolean = false): UnioneRisultato {
        val payload = mutableMapOf<String, Any>("gruppo_id" to gruppoId, "user_id" to userId, "ids" to ids)
        if (anteprima) payload["anteprima"] = true
        if (!nome.isNullOrBlank()) payload["nome"] = nome
        val req = Request.Builder()
            .url("$baseUrl/lista/unisci")
            .post(gson.toJson(payload).toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { response ->
            val body = response.body?.string().orEmpty()
            val raw: Map<String, Any?> = runCatching {
                gson.fromJson<Map<String, Any?>>(body, object : TypeToken<Map<String, Any?>>() {}.type)
            }.getOrNull().orEmpty()
            if (!response.isSuccessful) throw Exception(raw["error"] as? String ?: "Server ${response.code}")
            UnioneRisultato(
                nome = raw["nome"] as? String ?: "",
                gtin = raw["gtin"] as? String ?: "",
                linkUrl = raw["link_url"] as? String ?: "",
                foto = raw["foto"] as? Boolean ?: false,
                hasCategoria = raw["categoria_id"] != null
            )
        }
    }

    fun deleteFoto(itemId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/foto?user_id=$userId")
            .delete()
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun uploadFoto(itemId: Int, userId: Int, imageBytes: ByteArray): Boolean {
        val body = okhttp3.MultipartBody.Builder()
            .setType(okhttp3.MultipartBody.FORM)
            .addFormDataPart("user_id", userId.toString())
            .addFormDataPart("file", "foto.jpg",
                imageBytes.toRequestBody("image/jpeg".toMediaType()))
            .build()
        val req = Request.Builder()
            .url("$baseUrl/lista/$itemId/foto")
            .post(body)
            .auth()
            .build()
        return http.newCall(req).execute().use {
            if (it.code == 501) throw FotoNonDisponibile()
            it.isSuccessful
        }
    }

    /** Il server non accetta foto da questo account (ospite senza Telegram). */
    class FotoNonDisponibile : Exception("Le foto non sono disponibili per questo account")

    fun eseguiScopetta(gruppoId: Int, topicId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/lista/comprati?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .delete()
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun superScopetta(userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/lista/comprati/ovunque?user_id=$userId")
            .delete()
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun getChecklist(gruppoId: Int, topicId: Int, userId: Int): List<ChecklistItem> {
        val req = Request.Builder()
            .url("$baseUrl/checklist?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .auth()
            .build()
        val resp = http.newCall(req).execute()
        val body = resp.use { it.body!!.string() }
        if (!resp.isSuccessful) throw Exception("Server ${resp.code}: $body")
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw.map { i ->
            val nome = i["nome"] as? String ?: ""
            ChecklistItem(
                id        = (i["id"] as? Double)?.toInt() ?: 0,
                nome      = nome,
                nomeDisplay = (i["nome_display"] as? String)?.takeIf { it.isNotBlank() } ?: nome,
                conteggio = (i["conteggio"] as? Double)?.toInt() ?: 0,
                categoriaId = (i["categoria_id"] as? Double)?.toInt() ?: 0,
                categoriaNome = i["categoria_nome"] as? String ?: "",
                categoriaEffimera = i["categoria_effimera"] as? Boolean ?: false,
                gtin = i["gtin"] as? String ?: "",
                yukaUrl = i["yuka_url"] as? String ?: "",
                inLista   = i["in_lista"] as? Boolean ?: false
            )
        }
    }

    fun updateChecklistCategory(itemId: Int, userId: Int, category: CategoryChoice): Boolean {
        val payload = gson.toJson(
            mapOf(
                "user_id" to userId,
                "categoria_id" to category.id,
                "categoria_nome" to category.name,
                "categoria_effimera" to category.ephemeral
            )
        )
        val req = Request.Builder()
            .url("$baseUrl/checklist/$itemId/categoria")
            .patch(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    data class StoricoProdotto(
        val gtin: String,
        val descrizione: String,
        val utilizzi: Int,
        val acquistiConfermati: Int,
        val ultimoAcquisto: String
    )

    data class StoricoAcquisto(
        val id: Int,
        val nome: String,
        val nomeDisplay: String,
        val creatore: String,
        val acquirente: String,
        val updatedAt: String,
        val conteggio: Int,
        val categoriaNome: String,
        val categoriaEffimera: Boolean,
        val prodotti: List<StoricoProdotto>,
        val inLista: Boolean
    )

    fun getStoricoAcquisti(gruppoId: Int, topicId: Int): List<StoricoAcquisto> {
        val req = Request.Builder()
            .url("$baseUrl/storico/acquisti?gruppo_id=$gruppoId&topic_id=$topicId")
            .auth()
            .build()
        val resp = http.newCall(req).execute()
        val body = resp.use { it.body!!.string() }
        if (!resp.isSuccessful) throw Exception("Server ${resp.code}: $body")
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw.map { acquisto ->
            val nome = acquisto["nome"] as? String ?: ""
            val prodotti = (acquisto["prodotti"] as? List<*>)
                .orEmpty()
                .filterIsInstance<Map<*, *>>()
                .map { prodotto ->
                    StoricoProdotto(
                        gtin = prodotto["gtin"] as? String ?: "",
                        descrizione = prodotto["descrizione"] as? String ?: "",
                        utilizzi = (prodotto["utilizzi"] as? Double)?.toInt() ?: 0,
                        acquistiConfermati = (prodotto["acquisti_confermati"] as? Double)?.toInt() ?: 0,
                        ultimoAcquisto = prodotto["ultimo_acquisto"] as? String ?: ""
                    )
                }
            StoricoAcquisto(
                id         = (acquisto["id"] as? Double)?.toInt() ?: 0,
                nome       = nome,
                nomeDisplay = (acquisto["nome_display"] as? String)?.takeIf { it.isNotBlank() } ?: nome,
                creatore   = acquisto["creatore"] as? String ?: "",
                acquirente = acquisto["acquirente"] as? String ?: "",
                updatedAt  = acquisto["updated_at"] as? String ?: "",
                conteggio  = (acquisto["conteggio"] as? Double)?.toInt() ?: 0,
                categoriaNome = acquisto["categoria_nome"] as? String ?: "",
                categoriaEffimera = acquisto["categoria_effimera"] as? Boolean ?: false,
                prodotti    = prodotti,
                inLista    = acquisto["in_lista"] as? Boolean ?: false
            )
        }
    }

    fun toggleChecklistItem(gruppoId: Int, topicId: Int, nome: String, inLista: Boolean, userId: Int, gtin: String? = null): Boolean {
        val payload = mutableMapOf<String, Any>("gruppo_id" to gruppoId, "topic_id" to topicId,
                            "nome" to nome, "in_lista" to inLista, "user_id" to userId)
        gtin?.takeIf { it.isNotBlank() }?.let { payload["gtin"] = it }
        val body = gson.toJson(payload).toRequestBody("application/json".toMediaType())
        val req = Request.Builder().url("$baseUrl/checklist/toggle").post(body).auth().build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    /** Scarica la lista in PDF (B5). Ritorna null se non c'è nulla da comprare. */
    fun scaricaListaPdf(gruppoId: Int, topicId: Int, userId: Int): ByteArray? {
        val req = Request.Builder()
            .url("$baseUrl/lista/pdf?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .auth()
            .build()
        val lungo = http.newBuilder().readTimeout(90, TimeUnit.SECONDS).build()
        return lungo.newCall(req).execute().use {
            if (it.code == 404) null
            else if (!it.isSuccessful) throw java.io.IOException("HTTP ${it.code}")
            else it.body!!.bytes()
        }
    }

    /** Scarica la lista come pagina HTML autosufficiente. Ritorna null se non c'è nulla da comprare. */
    fun scaricaListaHtml(gruppoId: Int, topicId: Int, userId: Int): String? {
        val req = Request.Builder()
            .url("$baseUrl/lista/html?gruppo_id=$gruppoId&topic_id=$topicId&user_id=$userId")
            .auth()
            .build()
        val lungo = http.newBuilder().readTimeout(90, TimeUnit.SECONDS).build()
        return lungo.newCall(req).execute().use {
            if (it.code == 404) null
            else if (!it.isSuccessful) throw java.io.IOException("HTTP ${it.code}")
            else it.body!!.string()
        }
    }

    fun getFotoUrl(itemId: Int): String = "$baseUrl/foto/$itemId"

    fun getFavoriteFotoUrl(fileId: String, fileUniqueId: String): String =
        "$baseUrl/foto/preferito/$fileUniqueId".toHttpUrl().newBuilder()
            .addQueryParameter("file_id", fileId)
            .build()
            .toString()

    fun getToken(): String = token

    fun imageLoader(context: Context): ImageLoader =
        ImageLoader.Builder(context)
            .okHttpClient {
                OkHttpClient.Builder()
                    .connectTimeout(5, TimeUnit.SECONDS)
                    .readTimeout(30, TimeUnit.SECONDS)
                    .also { b ->
                        if (token.isNotEmpty()) b.addInterceptor { chain ->
                            chain.proceed(chain.request().newBuilder()
                                .header("Authorization", "Bearer $token").build())
                        }
                    }
                    .build()
            }
            .build()

    fun getGruppiTyped(userId: Int): List<GruppoItem> {
        val req = Request.Builder().url("$baseUrl/gruppi?user_id=$userId").auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw.map {
            val notificheOperazioni = when (val value = it["notifiche_operazioni"]) {
                is Boolean -> value
                is Double -> value.toInt() != 0
                is String -> value == "1" || value.equals("true", ignoreCase = true)
                else -> null
            }
            GruppoItem(
                id = (it["id"] as Double).toInt(),
                nome = it["nome"] as? String ?: "",
                notificheOperazioni = notificheOperazioni
            )
        }
    }

    fun setNotificheGruppo(gruppoId: Int, userId: Int, abilitate: Boolean): Boolean {
        val payload = mapOf("user_id" to userId, "abilitate" to abilitate)
        val body = gson.toJson(payload).toRequestBody(JSON_TYPE)
        val req = Request.Builder()
            .url("$baseUrl/gruppi/$gruppoId/notifiche")
            .patch(body)
            .auth()
            .build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun getTopics(gruppoId: Int): List<TopicItem> {
        val req = Request.Builder().url("$baseUrl/topics?gruppo_id=$gruppoId").auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw.map { TopicItem(topicId = (it["topic_id"] as Double).toInt(), nome = it["nome"] as? String ?: "") }
    }

    fun getCarte(gruppoId: Int, userId: Int): List<CartaFedeltaItem> {
        val req = Request.Builder().url("$baseUrl/carte?gruppo_id=$gruppoId&user_id=$userId").auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        return parseCarte(body)
    }

    fun getMieCarte(userId: Int, gruppoId: Int = 0): List<CartaFedeltaItem> {
        val req = Request.Builder()
            .url("$baseUrl/carte/mie?user_id=$userId&gruppo_id=$gruppoId")
            .auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        return parseCarte(body)
    }

    fun getCarteDisponibili(userId: Int): List<CartaFedeltaItem> {
        val req = Request.Builder()
            .url("$baseUrl/carte/disponibili?user_id=$userId")
            .auth().build()
        val body = http.newCall(req).execute().use { it.body!!.string() }
        return parseCarte(body)
    }

    /** Invia immagine al server per il decode barcode. Restituisce Pair(codice, formato) o null. */
    fun scanBarcode(imageBytes: ByteArray): Pair<String, String>? {
        val body = MultipartBody.Builder()
            .setType(MultipartBody.FORM)
            .addFormDataPart("immagine", "scan.jpg", imageBytes.toRequestBody("image/jpeg".toMediaType()))
            .build()
        val resp = http.newCall(Request.Builder().url("$baseUrl/carte/scan").post(body).auth().build())
            .execute()
        if (!resp.isSuccessful) return null
        val map: Map<String, String> = gson.fromJson(resp.body!!.string(),
            object : com.google.gson.reflect.TypeToken<Map<String, String>>() {}.type)
        val codice  = map["codice"]  ?: return null
        val formato = map["formato"] ?: "CODE128"
        return Pair(codice, formato)
    }

    fun creaCarta(userId: Int, nome: String, codice: String, formato: String? = null): Boolean {
        val payload = mutableMapOf<String, Any>("user_id" to userId, "nome" to nome, "codice" to codice)
        if (!formato.isNullOrBlank()) payload["formato"] = formato
        val body = gson.toJson(payload).toRequestBody("application/json".toMediaType())
        return http.newCall(Request.Builder().url("$baseUrl/carte").post(body).auth().build())
            .execute().use { it.isSuccessful }
    }

    fun eliminaCarta(cartaId: Int, userId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/carte/$cartaId?user_id=$userId").delete().auth().build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun collegaCarta(cartaId: Int, gruppoId: Int, userId: Int): Boolean {
        val payload = mapOf("gruppo_id" to gruppoId, "user_id" to userId)
        val body = gson.toJson(payload).toRequestBody("application/json".toMediaType())
        return http.newCall(Request.Builder().url("$baseUrl/carte/$cartaId/collega").post(body).auth().build())
            .execute().use { it.isSuccessful }
    }

    fun scollegaCarta(cartaId: Int, gruppoId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/carte/$cartaId/collega?gruppo_id=$gruppoId").delete().auth().build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    private fun parseCarte(body: String): List<CartaFedeltaItem> {
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(body, type)
        return raw.map { c ->
            CartaFedeltaItem(
                id                 = (c["id"] as Double).toInt(),
                nome               = c["nome"] as? String ?: "",
                codice             = c["codice"] as? String ?: "",
                formato            = c["formato"] as? String ?: "CODE128",
                condivisaConGruppo = c["condivisa"] as? Boolean ?: false,
                isMia              = c["mia"] as? Boolean ?: true
            )
        }
    }

    data class MeResult(val firstName: String, val lastName: String, val isCreator: Boolean)
    data class PendingUtente(val userId: Int, val username: String, val fullName: String, val requestedAt: String)
    data class AdminUtente(val userId: Int, val username: String, val fullName: String, val addedAt: String, val isCreator: Boolean)

    /** Recupera i dati utente dal server, incluso il flag creatore. */
    fun fetchMe(userId: Int): MeResult? {
        val req = Request.Builder().url("$baseUrl/me?user_id=$userId").auth().build()
        val resp = http.newCall(req).execute()
        if (!resp.isSuccessful) return null
        val map: Map<String, Any> = gson.fromJson(resp.body!!.string(), object : TypeToken<Map<String, Any>>() {}.type)
        return MeResult(
            firstName  = map["first_name"] as? String ?: "",
            lastName   = map["last_name"]  as? String ?: "",
            isCreator  = map["is_creator"] as? Boolean ?: false
        )
    }

    fun getAdminPending(userId: Int): List<PendingUtente> {
        val req = Request.Builder().url("$baseUrl/admin/pending?user_id=$userId").auth().build()
        val resp = http.newCall(req).execute()
        if (!resp.isSuccessful) return emptyList()
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(resp.body!!.string(), type)
        return raw.map { PendingUtente(
            userId      = (it["user_id"] as Double).toInt(),
            username    = it["username"]     as? String ?: "",
            fullName    = it["full_name"]    as? String ?: "",
            requestedAt = it["requested_at"] as? String ?: ""
        )}
    }

    fun approvaUtente(creatorId: Int, targetId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/admin/pending/$targetId/approva?user_id=$creatorId")
            .post("".toRequestBody(JSON_TYPE)).auth().build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun rifiutaUtente(creatorId: Int, targetId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/admin/pending/$targetId?user_id=$creatorId")
            .delete().auth().build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    fun getAdminUtenti(userId: Int): List<AdminUtente> {
        val req = Request.Builder().url("$baseUrl/admin/utenti?user_id=$userId").auth().build()
        val resp = http.newCall(req).execute()
        if (!resp.isSuccessful) return emptyList()
        val type = object : TypeToken<List<Map<String, Any>>>() {}.type
        val raw: List<Map<String, Any>> = gson.fromJson(resp.body!!.string(), type)
        return raw.map { AdminUtente(
            userId    = (it["user_id"] as Double).toInt(),
            username  = it["username"]  as? String ?: "",
            fullName  = it["full_name"] as? String ?: "",
            addedAt   = it["added_at"]  as? String ?: "",
            isCreator = it["is_creator"] as? Boolean ?: false
        )}
    }

    fun revocaUtente(creatorId: Int, targetId: Int): Boolean {
        val req = Request.Builder()
            .url("$baseUrl/admin/utenti/$targetId?user_id=$creatorId")
            .delete().auth().build()
        return http.newCall(req).execute().use { it.isSuccessful }
    }

    /** Valida il PIN e restituisce user_id + first_name, o null se non valido. */
    data class CollegaResult(val userId: Int, val firstName: String, val token: String? = null)
    fun collegaPin(pin: String): CollegaResult? {
        val payload = gson.toJson(mapOf("pin" to pin))
        val req = Request.Builder()
            .url("$baseUrl/collega")
            .post(payload.toRequestBody(JSON_TYPE))
            .auth()
            .build()
        val resp = http.newCall(req).execute()
        if (!resp.isSuccessful) {
            val errBody = runCatching { resp.body?.string() }.getOrNull() ?: ""
            throw Exception("HTTP ${resp.code}: $errBody")
        }
        val map: Map<String, Any> = gson.fromJson(resp.body!!.string(), object : TypeToken<Map<String, Any>>() {}.type)
        val uid = (map["user_id"] as? Double)?.toInt() ?: return null
        val name = map["first_name"] as? String ?: ""
        return CollegaResult(uid, name, (map["api_token"] as? String)?.takeIf { it.startsWith(PREFISSO_PERSONALE) })
    }

    const val PREFISSO_PERSONALE = "spt_"

    /**
     * Scambia il token unico con uno personale di questo dispositivo. Ritorna il nuovo token,
     * o null se il server non lo offre (versione vecchia, errore, rete): in quel caso non cambia nulla.
     */
    fun scambiaTokenPersonale(userId: Int): String? {
        val payload = gson.toJson(mapOf("user_id" to userId, "dispositivo" to "App Android"))
        val req = Request.Builder().url("$baseUrl/token/personale")
            .post(payload.toRequestBody(JSON_TYPE)).auth().build()
        return runCatching {
            http.newCall(req).execute().use { resp ->
                if (!resp.isSuccessful) return@use null
                val map: Map<String, Any> = gson.fromJson(resp.body!!.string(), object : TypeToken<Map<String, Any>>() {}.type)
                (map["api_token"] as? String)?.takeIf { it.startsWith(PREFISSO_PERSONALE) }
            }
        }.getOrNull()
    }
}
