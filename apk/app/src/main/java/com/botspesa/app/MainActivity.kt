package com.botspesa.app

import android.app.AlertDialog
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.view.Gravity
import android.view.Menu
import android.view.MenuItem
import android.view.ViewGroup
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.ImageView
import android.widget.PopupMenu
import android.widget.TextView
import android.widget.Toast
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.ActionBarDrawerToggle
import androidx.appcompat.app.AppCompatActivity
import androidx.appcompat.widget.Toolbar
import androidx.core.os.LocaleListCompat
import androidx.core.content.FileProvider
import androidx.core.content.ContextCompat
import androidx.drawerlayout.widget.DrawerLayout
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.recyclerview.widget.ItemTouchHelper
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import coil.load
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.google.android.material.floatingactionbutton.FloatingActionButton
import com.google.android.material.navigation.NavigationView
import com.google.android.material.snackbar.Snackbar
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URLDecoder
import java.text.NumberFormat
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.regex.Pattern

class MainActivity : AppCompatActivity() {

    private data class AddDestination(
        val gruppoId: Int,
        val topicId: Int,
        val label: String
    )

    private data class CategoriaOption(
        val id: Int?,
        val nome: String,
        val effimera: Boolean,
        val label: String
    )

    private data class ShareItem(
        val nome: String,
        val categoriaNome: String = "",
        val categoriaEffimera: Boolean = false
    )

    private companion object {
        const val LINK_MARKER = "[YUKA_LINK]"
        const val PREF_CHECKOUT_TAP = "checkout_tap_enabled"
        const val EXTRA_CTX_GRUPPO = "ctx_gruppo"
        const val EXTRA_CTX_TOPIC = "ctx_topic"
        const val SEGNO_ESTERNO = "\u2601\uFE0F" // come lo aggiunge GET /gruppi
    }

    private lateinit var recyclerView: RecyclerView
    private lateinit var adapter: SpesaAdapter
    private lateinit var drawerLayout: DrawerLayout
    private lateinit var tvGruppo: TextView
    private lateinit var tvTopic: TextView
    private lateinit var ivToolbarNotification: ImageView
    private val items = mutableListOf<SpesaItem>()
    private lateinit var favoritesStore: FavoritesStore
    private val notificheOperazioniPerGruppo = mutableMapOf<Int, Boolean>()
    private var pendingFotoItemId = 0
    private var pendingNuovoArticolo: String? = null
    private var pendingNuovoGruppoId = 0
    private var pendingNuovoTopicId = 0
    private var pendingSharedText: String? = null
    private var pendingSharedLink: String? = null
    private var pendingSharedBarcode: String? = null
    private var pendingProductItem: SpesaItem? = null
    private var pendingProductLookup = false
    private var cameraImageUri: Uri? = null
    // "": vista normale, "tutti": tutti gli articoli, "miei": i miei articoli
    private var vistaAttuale: String = ""

    // Gruppi che vivono sul server esterno (nome con ☁️): ogni lettura è una richiesta a quel server.
    private val gruppiEsterni = mutableSetOf<Int>()
    private var ultimoAggiornamento = 0L

    // Spesa in corso: qualcuno ha spuntato da poco, quindi la lista va tenuta più fresca.
    private var ultimaSpunta: Long? = null
    private var listaVista = ""
    private var presiVisti = emptySet<Int>()

    private val pickImageLauncher = registerForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        uri?.let(::gestisciFotoSelezionata)
    }
    private val takePhotoLauncher = registerForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        if (ok) cameraImageUri?.let(::gestisciFotoSelezionata)
    }
    private val requestCameraPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) launchCamera() else Toast.makeText(this, getString(R.string.permesso_fotocamera_negato), Toast.LENGTH_SHORT).show()
    }
    private val productScanLauncher = registerForActivityResult(ScanContract()) { result ->
        val lookupOnly = pendingProductLookup
        pendingProductLookup = false
        result.contents?.let { barcode ->
            val item = pendingProductItem
            pendingProductItem = null
            if (lookupOnly) caricaSchedaProdotto(barcode)
            else if (item == null) caricaAnteprimaProdotto(barcode)
            else associaProdotto(item, barcode)
        }
    }

    private val gruppoId  get() = prefs().getInt("gruppo_id", 1)
    private val topicId   get() = prefs().getInt("topic_id", 0)
    private val userId    get() = prefs().getInt("user_id", 0)
    private val firstName get() = prefs().getString("user_first_name", "") ?: ""
    private val lastName  get() = prefs().getString("user_last_name", "") ?: ""
    private val isCreator get() = prefs().getBoolean("is_creator", false)

    private fun aggiornaNomeUtente() {
        val navView = findViewById<com.google.android.material.navigation.NavigationView>(R.id.navView)
        val header = navView.getHeaderView(0)
        val tvUser = header.findViewById<TextView>(R.id.tvUserName)
        val nome = listOf(firstName, lastName).filter { it.isNotEmpty() }.joinToString(" ")
        if (nome.isNotEmpty()) tvUser.text = "👤 $nome"
        else tvUser.text = if (userId != 0) getString(R.string.utente_collegato) else getString(R.string.non_collegato)

        // Aggiorna sempre dal server per tenere is_creator sincronizzato
        if (userId != 0) {
            lifecycleScope.launch {
                val result = withContext(Dispatchers.IO) {
                    runCatching { ApiClient.fetchMe(userId) }.getOrNull()
                }
                if (result != null) {
                    prefs().edit()
                        .putString("user_first_name", result.firstName)
                        .putString("user_last_name",  result.lastName)
                        .putBoolean("is_creator",     result.isCreator)
                        .apply()
                    val n = listOf(result.firstName, result.lastName).filter { it.isNotEmpty() }.joinToString(" ")
                    tvUser.text = "👤 $n"
                    aggiornaVisibilitaAdmin()
                }
            }
        }
    }

    private fun aggiornaVisibilitaAdmin() {
        val navView = findViewById<com.google.android.material.navigation.NavigationView>(R.id.navView)
        navView.menu.findItem(R.id.nav_amministrazione)?.isVisible = isCreator
    }

    private fun mostraEsitoBreve(testo: String, successo: Boolean) {
        val snackbar = Snackbar.make(drawerLayout, testo, Snackbar.LENGTH_SHORT)
        val sfondo = if (successo) Color.parseColor("#2E7D32") else Color.parseColor("#C62828")
        snackbar.view.setBackgroundColor(sfondo)
        snackbar.setTextColor(Color.WHITE)
        snackbar.setActionTextColor(Color.WHITE)
        snackbar.show()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        LocalizationManager.applyAppLocale(this)
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        queueIncomingShareIntent(intent)
        applicaContestoDaIntent(intent)

        val prefs = prefs()
        favoritesStore = FavoritesStore(this)
        ApiClient.configure(
            url = prefs.getString("api_url", "http://10.0.2.2:4567") ?: "http://10.0.2.2:4567",
            tok = prefs.getString("api_token", "") ?: ""
        )
        sincronizzaPreferitiDalServer()

        adapter = SpesaAdapter(
            items      = items,
            onToggle   = ::toggleItem,
            onFoto     = ::apriFoto,
            onLink     = ::apriLinkArticolo,
            onProduct  = ::apriInformazioniProdotto,
            onContext  = ::selezionaContestoDaListaGlobale,
            isFavorite = favoritesStore::contains,
            onFavorite = ::toggleFavorite,
            contextColor = ::coloreSeparatoreContesto,
            notificationEnabled = { gruppoId -> notificheOperazioniPerGruppo[gruppoId] },
            singleContextList = { vistaAttuale.isEmpty() },
            onLongPress = { item, anchor -> mostraMenuContestuale(item, anchor) },
            tapCheckoutEnabled = { checkoutTapAbilitato() },
            userId = { userId },
            onAutore = ::cambiaAutore,
            onSectionLongPress = { item, anchor, label ->
                if (vistaAttuale.isEmpty()) mostraMenuSezione(item, anchor, label)
                else mostraMenuTopic(item, anchor)
            }
        )

        drawerLayout = findViewById(R.id.drawerLayout)
        val toolbar = findViewById<Toolbar>(R.id.toolbar)
        setSupportActionBar(toolbar)
        supportActionBar?.setDisplayShowTitleEnabled(false)
        val selectorView = layoutInflater.inflate(R.layout.toolbar_group_topic, toolbar, false)
        tvGruppo = selectorView.findViewById(R.id.tvGruppoSelector)
        tvTopic  = selectorView.findViewById(R.id.tvTopicSelector)
        ivToolbarNotification = selectorView.findViewById(R.id.ivToolbarNotification)
        tvGruppo.setOnClickListener { mostraDialogCambioGruppo() }
        tvTopic.setOnClickListener  { mostraDialogCambioTopic() }
        toolbar.addView(selectorView)
        val toggle = ActionBarDrawerToggle(
            this, drawerLayout, toolbar,
            R.string.open_drawer, R.string.close_drawer
        )
        drawerLayout.addDrawerListener(toggle)
        drawerLayout.addDrawerListener(object : DrawerLayout.SimpleDrawerListener() {
            override fun onDrawerOpened(drawerView: android.view.View) { aggiornaStrutturaDrawer() }
        })
        toggle.syncState()

        val navView = findViewById<NavigationView>(R.id.navView)
        val navHeader = navView.getHeaderView(0)
        navHeader.findViewById<TextView>(R.id.tvAppName).text =
            getString(R.string.app_name_version, BuildConfig.VERSION_NAME)

        val satispayMenuItem = navView.menu.findItem(R.id.nav_lancia_satispay)
        val satispayIcon = runCatching {
            packageManager.getApplicationIcon("com.satispay.customer")
        }.getOrNull()
        if (satispayIcon != null) {
            satispayMenuItem?.icon = satispayIcon
        }

        aggiornaTitoloCheckoutTap(navView)

        navView.setNavigationItemSelectedListener { item ->
            drawerLayout.closeDrawers()
            when (item.itemId) {
                R.id.nav_oggi             -> { vistaAttuale = "oggi"; aggiornaLista(); caricaInfoGruppo(); invalidateOptionsMenu() }
                R.id.nav_tutti            -> { vistaAttuale = "tutti"; aggiornaLista(); caricaInfoGruppo(); invalidateOptionsMenu() }
                R.id.nav_miei             -> { vistaAttuale = "miei"; aggiornaLista(); caricaInfoGruppo(); invalidateOptionsMenu() }
                R.id.nav_preferiti        -> {
                    PreferitiSheet.newInstance(gruppoId, topicId, userId)
                        .also { it.setOnItemAddedListener { aggiornaLista() } }
                        .show(supportFragmentManager, "preferiti")
                }
                R.id.nav_catalogo_prodotti -> {
                    CatalogoProdottiSheet.newInstance(gruppoId, topicId, userId)
                        .also { sheet ->
                            sheet.setOnInfoListener(::apriInformazioniCatalogo)
                            sheet.setOnItemAddedListener { aggiornaLista() }
                            sheet.setOnEditListener { prodotto ->
                                sheet.dismiss()
                                mostraDialogAggiungi(
                                    prefilledText = prodotto.name,
                                    prefilledLink = prodotto.yukaUrl.ifBlank { null },
                                    prefilledGtin = prodotto.gtin,
                                    prefilledCategoryName = prodotto.categoryName.ifBlank { null }
                                )
                            }
                        }
                        .show(supportFragmentManager, "catalogo_prodotti")
                }
                R.id.nav_modelli          -> {
                    ModelliSheet.newInstance(gruppoId, topicId, userId)
                        .also {
                            it.setOnModelChangedListener { aggiornaLista() }
                            it.setOnModelSharedListener(::condividiModello)
                        }
                        .show(supportFragmentManager, "modelli")
                }
                R.id.nav_checklist        -> {
                    val gNome = tvGruppo.text.toString().trimEnd('▾', ' ').trim()
                    val tNome = tvTopic.text.toString().trimEnd('▾', ' ').trim()
                    ChecklistSheet.newInstance(gruppoId, topicId, userId, gNome, tNome)
                        .also { it.setOnItemChangedListener { aggiornaLista() } }
                        .show(supportFragmentManager, "checklist")
                }
                    R.id.nav_storico          -> {
                        val gNome = tvGruppo.text.toString().trimEnd('▾', ' ').trim()
                        val tNome = tvTopic.text.toString().trimEnd('▾', ' ').trim()
                        StoricoAcquistiSheet.newInstance(gruppoId, topicId, userId, gNome, tNome)
                        .also { it.setOnItemChangedListener { aggiornaLista() } }
                        .show(supportFragmentManager, "storico_acquisti")
                    }
                R.id.nav_lancia_yuka      -> lanciaYukaLocale()
                R.id.nav_openfood         -> {
                    pendingProductLookup = true
                    avviaScannerInterno()
                }
                R.id.nav_lancia_satispay  -> lanciaSatispayLocale()
                R.id.nav_carte_disponibili -> apriCarteDisponibili()
                R.id.nav_gestione_carte    -> apriGestioneCarte()
                R.id.nav_collega_telegram  -> mostraDialogCollegaTelegram()
                R.id.nav_config_rete       -> mostraDialogConfigRete()
                R.id.nav_lingua            -> mostraDialogLingua()
                R.id.nav_colori_gruppi     -> mostraDialogColoriTopic()
                R.id.nav_checkout_tap      -> mostraDialogCheckoutTap()
                R.id.nav_amministrazione   -> AdminSheet.newInstance(userId).show(supportFragmentManager, "admin")
                else -> navDest[item.itemId]?.let { d ->
                    prefs().edit().putInt("gruppo_id", d.gruppoId).putInt("topic_id", d.topicId).apply()
                    vistaAttuale = ""
                    aggiornaLista(); caricaInfoGruppo(); invalidateOptionsMenu()
                }
            }
            // evidenzia solo viste e liste, non le voci che aprono schede/dialog
            item.itemId in setOf(R.id.nav_oggi, R.id.nav_tutti, R.id.nav_miei) || navDest.containsKey(item.itemId)
        }
        preparaDrawerGruppi(navView)

        recyclerView = findViewById(R.id.recyclerView)
        recyclerView.layoutManager = LinearLayoutManager(this)
        recyclerView.adapter = adapter
        ItemTouchHelper(swipeCallback).attachToRecyclerView(recyclerView)

        findViewById<FloatingActionButton>(R.id.fab).setOnClickListener {
            mostraDialogAggiungi()
        }

        aggiornaNomeUtente()
        // Chi usava l'indirizzo Tailscale passa al nome pubblico (se risponde) prima del primo caricamento.
        // Poi il token unico diventa personale (in silenzio; se non riesce resta quello di prima).
        migrando = true
        lifecycleScope.launch {
            if (MigrazioneIndirizzo.daMigrare(prefs.getString("api_url", null))) {
                val cambiato = withContext(Dispatchers.IO) { MigrazioneIndirizzo.esegui(prefs) }
                if (cambiato) Toast.makeText(this@MainActivity, R.string.indirizzo_migrato, Toast.LENGTH_LONG).show()
            }
            withContext(Dispatchers.IO) { runCatching { MigrazioneToken.esegui(prefs) } }
            migrando = false
            avvioIniziale(prefs)
        }

        // Polling: aggiorna la lista quando l'app è in foreground, ogni 5s. Per i gruppi esterni ogni 30s,
        // di nuovo 5s se negli ultimi 10 minuti è stato spuntato qualcosa.
        // Il controllo precede l'attesa: al ritorno in primo piano una lista vecchia si aggiorna subito.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                while (true) {
                    val esterno = vistaAttuale.isEmpty() && gruppoId in gruppiEsterni
                    val inSpesa = ultimaSpunta?.let { SystemClock.elapsedRealtime() - it < 600_000L } == true
                    val intervallo = if (esterno && !inSpesa) 30_000L else 5_000L
                    if (!migrando && SystemClock.elapsedRealtime() - ultimoAggiornamento >= intervallo) aggiornaLista()
                    delay(5_000)
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        queueIncomingShareIntent(intent)
        if (applicaContestoDaIntent(intent)) {
            evidenziaVoceDrawer()
            aggiornaLista()
            caricaInfoGruppo()
            invalidateOptionsMenu()
        }
        tryConsumePendingShare()
    }

    /** Contesto gruppo-topic passato dal widget: lo rende quello corrente dell'app. */
    private fun applicaContestoDaIntent(intent: Intent?): Boolean {
        if (intent == null || !intent.hasExtra(EXTRA_CTX_GRUPPO)) return false
        prefs().edit()
            .putInt("gruppo_id", intent.getIntExtra(EXTRA_CTX_GRUPPO, 0))
            .putInt("topic_id", intent.getIntExtra(EXTRA_CTX_TOPIC, 0))
            .apply()
        vistaAttuale = ""
        // consumati: una rotazione dell'activity non deve riapplicarli
        intent.removeExtra(EXTRA_CTX_GRUPPO)
        intent.removeExtra(EXTRA_CTX_TOPIC)
        return true
    }

    private fun queueIncomingShareIntent(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        if (intent.type?.startsWith("text/") != true) return

        val sharedSubject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }

        val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: sharedSubject
            ?: return

        val (descrizione, link) = extractSharePayload(sharedText, sharedSubject)
        pendingSharedText = descrizione
        pendingSharedLink = link
        pendingSharedBarcode = extractValidBarcode(sharedText) ?: extractValidBarcode(link.orEmpty())
    }

    private fun extractSharePayload(raw: String, subject: String?): Pair<String, String?> {
        val link = extractFirstUrl(raw)
        val candidates = mutableListOf<String>()
        raw.lineSequence()
            .map { normalizeCandidate(it) }
            .filter { it.isNotEmpty() }
            .filter { isLikelyHumanTitle(it) }
            .forEach { candidates.add(it) }

        subject
            ?.let { normalizeCandidate(it) }
            ?.takeIf { it.isNotEmpty() && isLikelyHumanTitle(it) }
            ?.let { candidates.add(0, it) }

        val descrizione = candidates
            .distinct()
            .maxByOrNull { titleScore(it) }
            ?: titleFromUrl(link)
            ?: "Prodotto Yuka"

        return Pair(descrizione, link)
    }

    private fun extractFirstUrl(raw: String): String? {
        val matcher = Pattern.compile("https?://\\S+").matcher(raw)
        return if (matcher.find()) matcher.group().trim() else null
    }

    private fun isSupportedRecipeUrl(url: String?): Boolean {
        return runCatching {
            val uri = Uri.parse(url)
            val host = uri.host?.lowercase(Locale.ROOT)
            when (host) {
                "monsieur-cuisine.com", "www.monsieur-cuisine.com" ->
                    uri.pathSegments.any { it.equals("recipe", ignoreCase = true) }
                "ricette.giallozafferano.it" -> uri.path?.endsWith(".html", ignoreCase = true) == true
                else -> false
            }
        }.getOrDefault(false)
    }

    private fun extractValidBarcode(raw: String): String? {
        return Regex("(?<!\\d)\\d{8,14}(?!\\d)")
            .findAll(raw)
            .map { it.value }
            .firstOrNull(::isValidGtin)
    }

    private fun isValidGtin(value: String): Boolean {
        if (value.length !in setOf(8, 12, 13, 14)) return false
        val digits = value.map { it.digitToInt() }
        val sum = digits.dropLast(1).reversed().mapIndexed { index, digit ->
            digit * if (index % 2 == 0) 3 else 1
        }.sum()
        return (10 - sum % 10) % 10 == digits.last()
    }

    private fun titleFromUrl(url: String?): String? {
        val value = url?.trim().orEmpty()
        if (value.isEmpty()) return null
        return runCatching {
            val clean = value.substringBefore('?').substringBefore('#').trimEnd('/')
            val slug = clean.substringAfterLast('/', "").trim()
            if (slug.isEmpty()) return@runCatching null
            URLDecoder.decode(slug, "UTF-8")
                .replace('-', ' ')
                .replace('_', ' ')
                .replace(Regex("\\s+"), " ")
                .trim()
                .replaceFirstChar { if (it.isLowerCase()) it.titlecase() else it.toString() }
                .takeIf { isLikelyHumanTitle(it) }
        }.getOrNull()
    }

    private fun normalizeCandidate(value: String): String {
        return value
            .removePrefix("- ")
            .removePrefix("• ")
            .removePrefix("▫️ ")
            .trim()
    }

    private fun isLikelyHumanTitle(value: String): Boolean {
        val v = value.trim()
        if (v.isEmpty()) return false
        if (v.startsWith("http", ignoreCase = true)) return false
        if (v.contains("yuka.io", ignoreCase = true)) return false
        if (v.equals("yuka", ignoreCase = true)) return false
        if (v.contains("scopri", ignoreCase = true)) return false

        val compact = v.replace(" ", "")
        val shortToken = compact.length <= 10 && compact.matches(Regex("^[A-Za-z0-9]+$"))
        if (shortToken) return false

        val hasLetters = v.any { it.isLetter() }
        return hasLetters && v.length >= 4
    }

    private fun titleScore(value: String): Int {
        val words = value.split(Regex("\\s+")).count { it.isNotBlank() }
        val letters = value.count { it.isLetter() }
        val bonusWords = if (words >= 2) 20 else 0
        return letters + bonusWords
    }

    // All'avvio: se il backup dei preferiti sul server (es. modificato dalla PWA) è più recente
    // dell'ultimo salvataggio locale, lo ripristina; senza server o senza backup non fa nulla.
    private fun sincronizzaPreferitiDalServer() {
        if (userId == 0 || !prefs().contains("api_url")) return
        lifecycleScope.launch {
            val ripristinato = withContext(Dispatchers.IO) {
                runCatching {
                    val backup = ApiClient.getBackupPreferiti(userId)
                    backup.kind == "favorites-backup" && backup.userId == userId && favoritesStore.restoreIfNewer(backup)
                }.getOrDefault(false)
            }
            if (ripristinato) {
                adapter.notifyDataSetChanged()
                Toast.makeText(this@MainActivity, getString(R.string.preferiti_aggiornati_dal_server), Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun tryConsumePendingShare() {
        val text = pendingSharedText ?: return
        val link = pendingSharedLink
        val barcode = pendingSharedBarcode
        if (!prefs().contains("api_url") || userId == 0) return

        pendingSharedText = null
        pendingSharedLink = null
        pendingSharedBarcode = null

        lifecycleScope.launch {
            if (isSupportedRecipeUrl(link)) {
                val recipe = withContext(Dispatchers.IO) {
                    runCatching { ApiClient.getRecipePreview(link!!) }
                }
                recipe.onSuccess(::mostraDialogImportRicetta)
                    .onFailure {
                        mostraEsitoBreve(it.message ?: getString(R.string.importazione_ricetta_fallita), false)
                    }
                return@launch
            }

            val (resolved, preview) = withContext(Dispatchers.IO) {
                if (text.equals("Prodotto Yuka", ignoreCase = true) && !link.isNullOrBlank()) {
                    Pair(
                        ApiClient.resolveSharedProductTitle(link),
                        barcode?.takeIf { BuildConfig.PRODUCT_SCAN_ENABLED }
                            ?.let { runCatching { ApiClient.getProductPreview(it) }.getOrNull() }
                    )
                } else {
                    Pair(
                        null,
                        barcode?.takeIf { BuildConfig.PRODUCT_SCAN_ENABLED }
                            ?.let { runCatching { ApiClient.getProductPreview(it) }.getOrNull() }
                    )
                }
            }
            val prefilled = resolved ?: text.takeUnless { it.equals("Prodotto Yuka", true) }
                ?: preview?.displayName
                ?: text
            mostraDialogAggiungi(prefilledText = prefilled, prefilledLink = link, productPreview = preview)
        }
    }

    private fun mostraDialogImportRicetta(preview: ApiClient.RecipePreview) {
        lifecycleScope.launch {
            val destinazioni = withContext(Dispatchers.IO) {
                runCatching {
                    val gruppi = ApiClient.getGruppiTyped(userId).filter { it.id != 0 }
                    buildList {
                        add(AddDestination(0, 0, getString(R.string.lista_personale)))
                        gruppi.forEach { gruppo ->
                            ApiClient.getTopics(gruppo.id).forEach { topic ->
                                add(AddDestination(gruppo.id, topic.topicId, "${gruppo.nome}: ${topic.nome}"))
                            }
                        }
                    }
                }
            }.getOrElse {
                mostraEsitoBreve(getString(R.string.impossibile_caricare_destinazioni), false)
                return@launch
            }

            val dp = resources.displayMetrics.density
            val categoriaInput = EditText(this@MainActivity).apply {
                setText(preview.title)
                selectAll()
                isSingleLine = true
            }
            val ingredientiInput = EditText(this@MainActivity).apply {
                setText(preview.ingredients.joinToString("\n"))
                gravity = Gravity.TOP
                minLines = 8
                maxLines = 14
            }
            val radioGroup = android.widget.RadioGroup(this@MainActivity).apply {
                orientation = android.widget.RadioGroup.VERTICAL
            }
            val currentIndex = destinazioni.indexOfFirst {
                it.gruppoId == gruppoId && it.topicId == topicId
            }.takeIf { it >= 0 } ?: 0
            destinazioni.forEachIndexed { index, destinazione ->
                radioGroup.addView(android.widget.RadioButton(this@MainActivity).apply {
                    id = android.view.View.generateViewId()
                    text = destinazione.label
                    tag = index
                    isChecked = index == currentIndex
                })
            }

            val content = android.widget.LinearLayout(this@MainActivity).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                setPadding((24 * dp).toInt(), 0, (24 * dp).toInt(), 0)
                addView(TextView(this@MainActivity).apply {
                    text = getString(
                        R.string.ricetta_porzioni,
                        preview.servings,
                        preview.servingUnit,
                        preview.ingredients.size
                    )
                    setPadding(0, 0, 0, (8 * dp).toInt())
                })
                addView(TextView(this@MainActivity).apply { text = getString(R.string.categoria_effimera) })
                addView(categoriaInput)
                addView(TextView(this@MainActivity).apply {
                    text = getString(R.string.ingredienti_uno_per_riga)
                    setPadding(0, (8 * dp).toInt(), 0, 0)
                })
                addView(ingredientiInput)
                addView(TextView(this@MainActivity).apply {
                    text = getString(R.string.destinazione)
                    setPadding(0, (8 * dp).toInt(), 0, 0)
                })
                addView(android.widget.ScrollView(this@MainActivity).apply { addView(radioGroup) },
                    android.widget.LinearLayout.LayoutParams(
                        android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                        (180 * dp).toInt()
                    ))
            }
            val dialog = AlertDialog.Builder(this@MainActivity)
                .setTitle(getString(R.string.importa_ricetta, preview.title))
                .setView(content)
                .setPositiveButton(R.string.aggiungi, null)
                .setNegativeButton(R.string.annulla, null)
                .create()
            dialog.setOnShowListener {
                dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                    val categoria = categoriaInput.text.toString().trim()
                    val ingredienti = ingredientiInput.text.lineSequence().map(String::trim).filter(String::isNotEmpty).toList()
                    when {
                        categoria.isEmpty() || categoria.contains('&') -> categoriaInput.error = getString(R.string.categoria_effimera_non_valida)
                        ingredienti.isEmpty() -> ingredientiInput.error = getString(R.string.inserisci_almeno_un_articolo)
                        else -> {
                            val radio = radioGroup.findViewById<android.widget.RadioButton>(radioGroup.checkedRadioButtonId)
                            val destinazione = destinazioni[radio.tag as Int]
                            dialog.dismiss()
                            lifecycleScope.launch {
                                val result = withContext(Dispatchers.IO) {
                                    runCatching {
                                        ApiClient.addRecipeItems(
                                            destinazione.gruppoId,
                                            destinazione.topicId,
                                            userId,
                                            ingredienti,
                                            categoria
                                        )
                                    }
                                }
                                result.onSuccess { ids ->
                                    aggiornaLista()
                                    mostraEsitoBreve(
                                        getString(R.string.ingredienti_importati, ids.size, ingredienti.size - ids.size),
                                        true
                                    )
                                }.onFailure {
                                    mostraEsitoBreve(it.message ?: getString(R.string.importazione_ricetta_fallita), false)
                                }
                            }
                        }
                    }
                }
            }
            dialog.show()
        }
    }

    override fun onCreateOptionsMenu(menu: Menu): Boolean {
        menuInflater.inflate(R.menu.toolbar_menu, menu)
        return true
    }

    override fun onPrepareOptionsMenu(menu: Menu): Boolean {
        menu.findItem(R.id.action_condividi)?.isVisible = vistaAttuale.isEmpty()
        menu.findItem(R.id.action_pdf)?.isVisible = vistaAttuale.isEmpty()
        menu.findItem(R.id.action_html)?.isVisible = vistaAttuale.isEmpty()
        return super.onPrepareOptionsMenu(menu)
    }

    override fun onOptionsItemSelected(item: MenuItem): Boolean {
        return when (item.itemId) {
            R.id.action_scopetta -> { mostraScopettaConferma(); true }
            R.id.action_condividi -> { condividiListaCorrente(); true }
            R.id.action_pdf -> { condividiListaPdf(); true }
            R.id.action_html -> { condividiListaHtml(); true }
            R.id.action_carte    -> { CarteSheet.newInstance(gruppoId, userId).show(supportFragmentManager, "carte"); true }
            else -> super.onOptionsItemSelected(item)
        }
    }

    private fun condividiListaPdf() {
        lifecycleScope.launch {
            val risultato = withContext(Dispatchers.IO) {
                runCatching { ApiClient.scaricaListaPdf(gruppoId, topicId, userId) }
            }
            val bytes = risultato.getOrElse {
                Toast.makeText(this@MainActivity, R.string.lista_pdf_errore, Toast.LENGTH_SHORT).show()
                return@launch
            }
            if (bytes == null) {
                Toast.makeText(this@MainActivity, R.string.lista_pdf_vuota, Toast.LENGTH_SHORT).show()
                return@launch
            }
            val file = File(cacheDir, "lista-spesa.pdf").apply { writeBytes(bytes) }
            val uri = FileProvider.getUriForFile(this@MainActivity, "${packageName}.fileprovider", file)
            androidx.appcompat.app.AlertDialog.Builder(this@MainActivity)
                .setTitle(R.string.lista_pdf)
                .setPositiveButton(R.string.lista_pdf_anteprima) { _, _ ->
                    val view = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/pdf")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    runCatching { startActivity(view) }.onFailure {
                        Toast.makeText(this@MainActivity, R.string.lista_pdf_nessun_lettore, Toast.LENGTH_LONG).show()
                    }
                }
                .setNeutralButton(R.string.lista_pdf_condividi) { _, _ ->
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "application/pdf"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(Intent.createChooser(send, getString(R.string.lista_pdf)))
                }
                .setNegativeButton(android.R.string.cancel, null)
                .show()
        }
    }

    private fun condividiListaHtml() {
        lifecycleScope.launch {
            val risultato = withContext(Dispatchers.IO) {
                runCatching { ApiClient.scaricaListaHtml(gruppoId, topicId, userId) }
            }
            val html = risultato.getOrElse {
                Toast.makeText(this@MainActivity, R.string.lista_pdf_errore, Toast.LENGTH_SHORT).show()
                return@launch
            }
            if (html == null) {
                Toast.makeText(this@MainActivity, R.string.lista_pdf_vuota, Toast.LENGTH_SHORT).show()
                return@launch
            }
            androidx.appcompat.app.AlertDialog.Builder(this@MainActivity)
                .setTitle(R.string.lista_html)
                .setPositiveButton(R.string.lista_pdf_anteprima) { _, _ -> mostraAnteprimaHtml(html) }
                .setNeutralButton(R.string.lista_pdf_condividi) { _, _ ->
                    val file = File(cacheDir, "lista-spesa.html").apply { writeText(html) }
                    val uri = FileProvider.getUriForFile(this@MainActivity, "${packageName}.fileprovider", file)
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "text/html"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(Intent.createChooser(send, getString(R.string.lista_html)))
                }
                .setNegativeButton(android.R.string.cancel, null)
                .show()
        }
    }

    // Anteprima dentro l'app: la pagina è autosufficiente, le spunte funzionano anche qui.
    @android.annotation.SuppressLint("SetJavaScriptEnabled")
    private fun mostraAnteprimaHtml(html: String) {
        val web = android.webkit.WebView(this).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            webViewClient = object : android.webkit.WebViewClient() {
                override fun shouldOverrideUrlLoading(view: android.webkit.WebView, request: android.webkit.WebResourceRequest): Boolean {
                    runCatching { startActivity(Intent(Intent.ACTION_VIEW, request.url)) }
                    return true
                }
            }
            loadDataWithBaseURL("https://lista.spesa.local/", html, "text/html", "utf-8", null)
        }
        val dialog = android.app.Dialog(this, android.R.style.Theme_DeviceDefault_Light_NoActionBar)
        dialog.setContentView(web)
        dialog.show()
    }

    private fun condividiListaCorrente() {
        val daComprare = items.filter { !it.isBought && !it.isDeleted && it.disponibile }
        val nomeGruppo = tvGruppo.text.toString().trimEnd('▾', ' ').trim()
        val nomeTopic = tvTopic.text.toString().trimEnd('▾', ' ').trim()
        condividiItems(
            titolo = "🛒 Lista spesa: $nomeGruppo",
            subject = "Lista spesa: $nomeGruppo",
            topic = nomeTopic,
            elementi = daComprare.map(::shareItem)
        )
    }

    private fun condividiModello(modello: ApiClient.Modello) {
        val nomeGruppo = tvGruppo.text.toString().trimEnd('▾', ' ').trim()
        val nomeTopic = tvTopic.text.toString().trimEnd('▾', ' ').trim()
        condividiItems(
            titolo = "📋 Modello: ${modello.nome}",
            subject = "Modello spesa: ${modello.nome}",
            gruppo = nomeGruppo,
            topic = nomeTopic,
            elementi = modello.items.map(::shareItemFromModello)
        )
    }

    private fun condividiItems(
        titolo: String,
        subject: String,
        gruppo: String? = null,
        topic: String? = null,
        elementi: List<ShareItem>
    ) {
        val itemsDaCondividere = elementi.filter { it.nome.isNotBlank() }
        if (itemsDaCondividere.isEmpty()) {
            Toast.makeText(this, getString(R.string.nessun_articolo_da_condividere), Toast.LENGTH_SHORT).show()
            return
        }

        val aggiornatoIl = LocalDateTime.now().format(DateTimeFormatter.ofPattern("dd/MM/yyyy 'alle' HH:mm"))
        val gruppiPerCategoria = linkedMapOf<String, MutableList<String>>()

        itemsDaCondividere.forEach { item ->
            val marker = if (item.categoriaEffimera) "◌" else "▣"
            val categoriaLabel = if (item.categoriaNome.isBlank()) "Senza categoria" else item.categoriaNome.trim()
            val chiaveCategoria = if (item.categoriaEffimera) "$marker ${categoriaLabel.lowercase(Locale.ROOT)}" else "$marker $categoriaLabel"
            gruppiPerCategoria.getOrPut(chiaveCategoria) { mutableListOf() }.add(item.nome.trim())
        }

        val testo = buildString {
            appendLine(titolo)
            gruppo?.takeIf { it.isNotEmpty() }?.let { appendLine("👥 Gruppo: $it") }
            topic?.takeIf { it.isNotEmpty() }?.let { appendLine("📍 Reparto: $it") }
            appendLine()

            gruppiPerCategoria.forEach { (categoria, nomi) ->
                appendLine("▣ $categoria")
                nomi.forEach { appendLine("• $it") }
                appendLine()
            }

            append("Aggiornata il $aggiornatoIl")
        }

        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, subject)
            putExtra(Intent.EXTRA_TEXT, testo)
        }
        startActivity(Intent.createChooser(intent, getString(R.string.scegli_app_condivisione)))
    }

    private fun shareItem(item: SpesaItem) = ShareItem(
        nome = item.nome,
        categoriaNome = item.categoriaNome,
        categoriaEffimera = item.categoriaEffimera
    )

    private fun shareItemFromModello(item: String): ShareItem {
        val parts = item.split("&", limit = 2)
        return ShareItem(
            nome = parts.first().trim(),
            categoriaNome = parts.getOrNull(1)?.trim().orEmpty(),
            categoriaEffimera = parts.getOrNull(1)?.isNotBlank() == true
        )
    }

    private fun mostraScopettaConferma() {
        val daPulire = items.count { it.isBought || it.isDeleted }
        if (daPulire == 0) {
            Toast.makeText(this, getString(R.string.nessun_articolo_da_pulire), Toast.LENGTH_SHORT).show()
            return
        }
        val titolo = if (vistaAttuale.isNotEmpty()) "🧹 Superscopetta" else getString(R.string.scopetta)
        val msg = if (vistaAttuale.isNotEmpty())
            "Rimuovere da tutti i gruppi gli articoli segnati come comprati o già cancellati?"
        else
            getString(R.string.conferma_pulizia, daPulire, if (daPulire == 1) getString(R.string.articolo_singolare) else getString(R.string.articoli_plurale))
        AlertDialog.Builder(this)
            .setTitle(titolo)
            .setMessage(msg)
            .setPositiveButton(R.string.rimuovi) { _, _ -> eseguiScopetta() }
            .setNegativeButton(R.string.annulla, null)
            .show()
    }

    private fun eseguiScopetta() {
        lifecycleScope.launch {
            val ok = withContext(Dispatchers.IO) {
                if (vistaAttuale.isNotEmpty())
                    runCatching { ApiClient.superScopetta(userId) }.getOrDefault(false)
                else
                    runCatching { ApiClient.eseguiScopetta(gruppoId, topicId, userId) }.getOrDefault(false)
            }
            if (ok) aggiornaLista()
            else Toast.makeText(this@MainActivity, getString(R.string.errore_scopetta), Toast.LENGTH_SHORT).show()
        }
    }

    // Colori toolbar per topic: chiave = substring del nome topic (lowercase)
    private val topicColors = mapOf(
        "giovi"   to R.color.topic_verde,
        "imperia" to R.color.topic_giallo,
        "tutti"   to R.color.topic_arancio
    )

    // Palette predefinita per il picker colori topic
    private val colorPalette = listOf(
        android.graphics.Color.parseColor("#1976D2") to "Blu",
        android.graphics.Color.parseColor("#2E7D32") to "Verde",
        android.graphics.Color.parseColor("#00695C") to "Teal",
        android.graphics.Color.parseColor("#E65100") to "Arancio",
        android.graphics.Color.parseColor("#C62828") to "Rosso",
        android.graphics.Color.parseColor("#6A1B9A") to "Viola",
        android.graphics.Color.parseColor("#283593") to "Indaco",
        android.graphics.Color.parseColor("#4E342E") to "Marrone"
    )

    private fun topicColorDefault(nome: String): Int {
        val lc = nome.lowercase()
        val res = topicColors.entries.firstOrNull { lc.contains(it.key) }?.value ?: R.color.colorPrimary
        return getColor(res)
    }

    private fun applicaColoreToolbar(gruppoId: Int, topicNome: String) {
        val color = if (gruppoId == 0) {
            coloreListaPersonale()
        } else {
            coloreTopic(gruppoId, topicId, topicNome)
        }
        findViewById<androidx.appcompat.widget.Toolbar>(R.id.toolbar).setBackgroundColor(color)
        window.statusBarColor = color
    }

    private fun coloreSeparatoreContesto(item: SpesaItem): Int {
        if (item.gruppoId == 0) return coloreListaPersonale()
        val topicNome = item.nomeTopic.ifEmpty {
            if (vistaAttuale.isEmpty()) {
                return@ifEmpty tvTopic.text.toString().trimEnd('▾', ' ').trim()
            }
            item.nomeContesto.substringAfter(" • ", "")
        }
        return coloreTopic(item.gruppoId, item.topicId, topicNome)
    }

    private fun coloreListaPersonale(): Int = prefs().getInt(
        "personal_list_color",
        Color.parseColor("#455A64")
    )

    private fun coloreTopic(gruppoId: Int, topicId: Int, topicNome: String): Int {
        val p = prefs()
        val colorKey = "topic_color_${gruppoId}_$topicId"
        val legacyKey = "topic_color_$topicId"
        return when {
            p.contains(colorKey) -> p.getInt(colorKey, 0)
            p.contains(legacyKey) -> p.getInt(legacyKey, 0)
            else -> topicColorDefault(topicNome)
        }
    }

    // Swipe destra = toggle comprato, swipe sinistra = soft delete / undo
    private val swipeCallback = object : ItemTouchHelper.SimpleCallback(
        0, ItemTouchHelper.RIGHT or ItemTouchHelper.LEFT
    ) {
        override fun onMove(rv: RecyclerView, vh: RecyclerView.ViewHolder, t: RecyclerView.ViewHolder) = false

        override fun onSwiped(viewHolder: RecyclerView.ViewHolder, direction: Int) {
            val pos = viewHolder.adapterPosition
            if (pos == RecyclerView.NO_POSITION) return
            val item = items[pos]
            // Niente notifyItemChanged qui: interromperebbe l'animazione di rientro dello swipe ancora in corso
            // e impedirebbe a clearView() di ripristinare translationX/alpha correttamente (bug dello sfondo "incollato").
            // Il refresh visivo arriva comunque da aggiornaLista() al termine della chiamata di rete.
            when (direction) {
                ItemTouchHelper.RIGHT -> toggleItem(item)
                ItemTouchHelper.LEFT -> toggleDeleteItem(item)
            }
        }

        override fun clearView(recyclerView: RecyclerView, viewHolder: RecyclerView.ViewHolder) {
            super.clearView(recyclerView, viewHolder)
            viewHolder.itemView.translationX = 0f
            viewHolder.itemView.alpha = 1f
            recyclerView.postInvalidateOnAnimation()
        }

        override fun onSelectedChanged(viewHolder: RecyclerView.ViewHolder?, actionState: Int) {
            super.onSelectedChanged(viewHolder, actionState)
            if (actionState == ItemTouchHelper.ACTION_STATE_IDLE) {
                recyclerView.postInvalidateOnAnimation()
            }
        }

        private val greenPaint = android.graphics.Paint().apply { color = android.graphics.Color.parseColor("#43A047") }
        private val redPaint = android.graphics.Paint().apply { color = android.graphics.Color.parseColor("#E53935") }
        private val iconPaint = android.graphics.Paint().apply {
            color = android.graphics.Color.WHITE
            textSize = 48f
            textAlign = android.graphics.Paint.Align.CENTER
            isAntiAlias = true
        }

        // Sfondo colorato "in stile Gmail" che segue lo swipe: verde verso destra (comprato), rosso verso sinistra (elimina)
        override fun onChildDraw(
            c: android.graphics.Canvas,
            recyclerView: RecyclerView,
            viewHolder: RecyclerView.ViewHolder,
            dX: Float,
            dY: Float,
            actionState: Int,
            isCurrentlyActive: Boolean
        ) {
            val itemView = viewHolder.itemView
            if (actionState == ItemTouchHelper.ACTION_STATE_SWIPE && dX != 0f) {
                val top = itemView.top.toFloat()
                val bottom = itemView.bottom.toFloat()
                val textY = top + (bottom - top) / 2f - (iconPaint.descent() + iconPaint.ascent()) / 2f
                if (dX > 0) {
                    c.drawRect(itemView.left.toFloat(), top, itemView.left + dX, bottom, greenPaint)
                    c.drawText("✓", itemView.left + dX / 2f, textY, iconPaint)
                } else {
                    c.drawRect(itemView.right + dX, top, itemView.right.toFloat(), bottom, redPaint)
                    c.drawText("🗑", itemView.right + dX / 2f, textY, iconPaint)
                }
            }
            super.onChildDraw(c, recyclerView, viewHolder, dX, dY, actionState, isCurrentlyActive)
        }
    }

    private fun mostraDialogImpostazioni() = mostraDialogConfigRete()

    private fun apriGestioneCarte() {
        // Recupera il nome del gruppo attuale per mostrarlo nella sezione condivisioni
        val gNome = tvGruppo.text.toString().trimEnd('▾', ' ')
        GestioneCarteSheet.newInstance(gruppoId, userId, gNome)
            .show(supportFragmentManager, "gestione_carte")
    }

    private fun apriCarteDisponibili() {
        GestioneCarteSheet.newInstance(gruppoId, userId, "", GestioneCarteSheet.MODE_DISPONIBILI)
            .show(supportFragmentManager, "carte_disponibili")
    }

    private fun lanciaYukaLocale() {
        lanciaAppGenerica(
            packageName = "io.yuka.android",
            activityClass = ".main.RootActivity",
            fallbackUrl = "https://play.google.com/store/apps/details?id=io.yuka.android",
            displayName = "Yuka"
        )
    }

    private fun avviaScansioneProdotto() {
        val yukaIntent = packageManager.getLaunchIntentForPackage("io.yuka.android")
        if (yukaIntent == null) {
            avviaScannerInterno()
            return
        }

        AlertDialog.Builder(this)
            .setTitle(R.string.scansiona_prodotto)
            .setItems(arrayOf(getString(R.string.con_yuka), getString(R.string.con_bot_spesa))) { _, which ->
                if (which == 0) {
                    Toast.makeText(
                        this,
                        "Dopo la scansione condividi il prodotto con Bot Spesa",
                        Toast.LENGTH_LONG
                    ).show()
                    startActivity(yukaIntent)
                } else {
                    avviaScannerInterno()
                }
            }
            .setNegativeButton("Annulla", null)
            .show()
    }

    private fun avviaScannerInterno() {
        productScanLauncher.launch(
            ScanOptions()
                .setPrompt(getString(R.string.inquadra_barcode_prodotto))
                .setDesiredBarcodeFormats(ScanOptions.PRODUCT_CODE_TYPES)
                .setCaptureActivity(ProductScanActivity::class.java)
                .setBeepEnabled(false)
                .setOrientationLocked(true)
        )
    }

    private fun caricaAnteprimaProdotto(barcode: String) {
        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getProductPreview(barcode) }.getOrNull()
            }
            if (preview == null) {
                Toast.makeText(this@MainActivity, getString(R.string.prodotto_non_trovato), Toast.LENGTH_LONG).show()
                mostraDialogAggiungi()
            } else {
                mostraDialogAggiungi(prefilledText = preview.displayName, productPreview = preview)
            }
        }
    }

    private fun caricaSchedaProdotto(barcode: String) {
        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getProductPreview(barcode, forceRefresh = true) }.getOrNull()
            }
            if (preview == null) {
                Toast.makeText(this@MainActivity, R.string.prodotto_non_trovato, Toast.LENGTH_LONG).show()
            } else {
                mostraInformazioniProdotto(preview, allowAdd = true)
            }
        }
    }

    private fun apriInformazioniProdotto(item: SpesaItem) {
        if (item.gtin.isBlank()) {
            val scansiona = {
                pendingProductItem = item
                avviaScannerInterno()
            }
            // articolo di un negozio senza barcode (IKEA, Decathlon, ...): prima di tutto la sua pagina
            if (item.linkNegozio) offriSitoNegozio(item, scansiona) else scansiona()
            return
        }
        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getProductPreview(item.gtin) }.getOrNull()
            }
            if (preview == null) {
                if (item.linkNegozio) {
                    // prodotto importato da un negozio, senza scheda nutrizionale: si offre la pagina del negozio
                    offriSitoNegozio(item)
                } else {
                    Toast.makeText(this@MainActivity, R.string.prodotto_non_trovato, Toast.LENGTH_LONG).show()
                }
            } else {
                mostraInformazioniProdotto(preview)
            }
        }
    }

    private fun offriSitoNegozio(item: SpesaItem, scansiona: (() -> Unit)? = null) {
        val dialogo = androidx.appcompat.app.AlertDialog.Builder(this)
            .setTitle(item.nome)
            .setPositiveButton(R.string.apri_sito_negozio) { _, _ -> apriBrowserFallback(item.linkUrl.trim()) }
            .setNegativeButton(android.R.string.cancel, null)
        if (scansiona == null) dialogo.setMessage(R.string.scheda_non_disponibile)
        else dialogo.setNeutralButton(R.string.scansiona_prodotto) { _, _ -> scansiona() }
        dialogo.show()
    }

    private fun associaProdotto(item: SpesaItem, barcode: String) {
        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getProductPreview(barcode) }.getOrNull()
            }
            if (preview == null) {
                Toast.makeText(this@MainActivity, R.string.prodotto_non_trovato, Toast.LENGTH_LONG).show()
                return@launch
            }
            val associato = withContext(Dispatchers.IO) {
                runCatching { ApiClient.associateProduct(item.id, item.gruppoId, userId, preview.barcode) }
                    .getOrDefault(false)
            }
            if (!associato) {
                mostraEsitoBreve("Impossibile associare il prodotto", false)
                return@launch
            }
            aggiornaLista()
            mostraInformazioniProdotto(preview)
        }
    }

    private fun mostraInformazioniProdotto(preview: ApiClient.ProductPreview, allowAdd: Boolean = false) {
        ProductInfoDialog.show(
            context = this,
            preview = preview,
            details = productPreviewText(preview),
            onAdd = if (allowAdd) {
                { mostraDialogAggiungi(prefilledText = preview.displayName, productPreview = preview) }
            } else null,
            onRefresh = { aggiornaInformazioniProdotto(preview.barcode) }
        )
    }

    private fun aggiornaInformazioniProdotto(barcode: String) {
        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getProductPreview(barcode, forceRefresh = true) }.getOrNull()
            }
            if (preview == null) {
                Toast.makeText(this@MainActivity, R.string.prodotto_non_trovato, Toast.LENGTH_LONG).show()
            } else {
                mostraInformazioniProdotto(preview)
            }
        }
    }

    private fun apriInformazioniCatalogo(prodotto: ApiClient.CatalogProduct) {
        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getProductPreview(prodotto.gtin) }.getOrNull()
            }
            if (preview == null) {
                Toast.makeText(this@MainActivity, R.string.prodotto_non_trovato, Toast.LENGTH_LONG).show()
            } else {
                mostraInformazioniProdotto(preview)
            }
        }
    }

    private fun lanciaSatispayLocale() {
        lanciaAppGenerica(
            packageName = "com.satispay.customer",
            activityClass = ".main.SplashActivity",
            fallbackUrl = "https://play.google.com/store/apps/details?id=com.satispay.customer",
            displayName = "Satispay"
        )
    }

    private fun lanciaAppGenerica(
        packageName: String,
        activityClass: String,
        fallbackUrl: String,
        displayName: String
    ) {
        val explicitIntent = try {
            Intent(Intent.ACTION_MAIN).apply {
                component = ComponentName(packageName, "$packageName$activityClass")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
        } catch (_: Exception) {
            null
        }

        if (explicitIntent != null) {
            try {
                startActivity(explicitIntent)
                return
            } catch (_: Exception) {
            }
        }

        val fallbackMessage = "$displayName non installata"
        Snackbar.make(drawerLayout, fallbackMessage, Snackbar.LENGTH_SHORT)
            .setAction(getString(R.string.apri)) {
                try {
                    val storeIntent = Intent(Intent.ACTION_VIEW, Uri.parse(fallbackUrl)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(storeIntent)
                } catch (_: Exception) {
                    Toast.makeText(this, getString(R.string.impossibile_aprire_link), Toast.LENGTH_SHORT).show()
                }
            }
            .show()
    }

    private fun mostraDialogCollegaTelegram(primoAvvio: Boolean = false) {
        val dp = resources.displayMetrics.density
        val layout = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            setPadding((24 * dp).toInt(), (16 * dp).toInt(), (24 * dp).toInt(), 8)
        }
        android.widget.TextView(this).apply {
            text = "Serve un PIN a 6 cifre.\n\n• Se usi Telegram: scrivi al bot /collegaapp.\n• Se sei un ospite: chiedilo a chi gestisce il gruppo (vale 60 minuti, una volta sola).\n\nInseriscilo qui sotto:"
            setPadding(0, 0, 0, (12 * dp).toInt())
        }.also { layout.addView(it) }
        val etPin = EditText(this).apply {
            hint = "PIN a 6 cifre"
            inputType = android.text.InputType.TYPE_CLASS_NUMBER
            maxLines = 1
        }
        layout.addView(etPin)
        val dlg = AlertDialog.Builder(this)
            .setTitle("Collega account Telegram")
            .setView(layout)
            .setPositiveButton("Collega", null)
            .also { if (!primoAvvio) it.setNegativeButton("Annulla", null) }
            .create()
        dlg.setOnShowListener {
            dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val pin = etPin.text.toString().trim()
                if (pin.length != 6) {
                    etPin.error = "Inserisci 6 cifre"
                    return@setOnClickListener
                }
                dlg.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = false
                lifecycleScope.launch {
                    val result = withContext(Dispatchers.IO) {
                        runCatching { ApiClient.collegaPin(pin) }
                    }
                    dlg.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = true
                    result.onSuccess { r ->
                        if (r != null) {
                            val editor = prefs().edit()
                                .putInt("user_id", r.userId)
                                .putString("user_first_name", r.firstName)
                            // Il collegamento col PIN dà un token personale di questo dispositivo
                            if (r.token != null) editor.putString("api_token", r.token)
                            editor.apply()
                            if (r.token != null) {
                                ApiClient.configure(prefs().getString("api_url", "") ?: "", r.token)
                            }
                            aggiornaNomeUtente()
                            Toast.makeText(this@MainActivity, "\u2713 Benvenuto, ${r.firstName}!", Toast.LENGTH_LONG).show()
                            dlg.dismiss()
                            tryConsumePendingShare()
                        } else {
                            etPin.error = getString(R.string.pin_non_valido)
                        }
                    }.onFailure { e ->
                        etPin.error = e.message ?: getString(R.string.errore_di_rete)
                    }
                }
            }
        }
        dlg.show()
    }

    private fun mostraDialogConfigRete(primoAvvio: Boolean = false) {
        val p = prefs()
        val layout = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            setPadding(48, 16, 48, 8)
        }
        val etUrl = EditText(this).apply {
            hint = "https://bennyspesapub.duckdns.org:4443"
            setText(p.getString("api_url", "http://10.0.2.2:4567"))
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_VARIATION_URI
        }
        val etToken = EditText(this).apply {
            hint = "Token (lascia vuoto se non richiesto)"
            setText(p.getString("api_token", ""))
        }
        android.widget.TextView(this).apply { text = "URL server" }.also { layout.addView(it) }
        layout.addView(etUrl)
        android.widget.TextView(this).apply {
            text = "Token"
            setPadding(0, 16, 0, 0)
        }.also { layout.addView(it) }
        layout.addView(etToken)
        val dlg = AlertDialog.Builder(this)
            .setTitle(getString(R.string.nav_config_rete))
            .setView(layout)
            .setPositiveButton(R.string.salva, null)
            .also { if (!primoAvvio) it.setNegativeButton(R.string.annulla, null) }
            .create()
        dlg.setOnShowListener {
            dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val url   = etUrl.text.toString().trimEnd('/')
                val token = etToken.text.toString().trim()
                if (!url.startsWith("http://") && !url.startsWith("https://")) {
                    etUrl.error = getString(R.string.inserisci_url_completo)
                    return@setOnClickListener
                }
                ApiClient.configure(url = url, tok = token)
                dlg.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = false
                lifecycleScope.launch {
                    val raggiungibile = withContext(Dispatchers.IO) { ApiClient.ping() }
                    dlg.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = true
                    if (!raggiungibile) {
                        etUrl.error = getString(R.string.server_non_raggiungibile)
                        return@launch
                    }
                    p.edit().putString("api_url", url).putString("api_token", token).apply()
                    dlg.dismiss()
                    aggiornaLista()
                    caricaInfoGruppo()
                    if (primoAvvio && userId == 0) {
                        mostraDialogCollegaTelegram(primoAvvio = true)
                    } else {
                        tryConsumePendingShare()
                    }
                }
            }
        }
        dlg.show()
    }

    private fun mostraDialogLingua() {
        val opzioni = LocalizationManager.supportedLanguages()
        val currentCode = LocalizationManager.currentLanguageCode(this)
        val currentIndex = opzioni.indexOfFirst { it.code == currentCode }.takeIf { it >= 0 } ?: 0

        AlertDialog.Builder(this)
            .setTitle(R.string.dialog_lingua_titolo)
            .setSingleChoiceItems(opzioni.map { it.label }.toTypedArray(), currentIndex) { dialog, position ->
                val selected = opzioni[position].code
                if (selected != currentCode) {
                    LocalizationManager.applyLanguage(this, selected)
                    recreate()
                }
                dialog.dismiss()
            }
            .setNegativeButton("Annulla", null)
            .show()
    }

    private fun checkoutTapAbilitato(): Boolean = prefs().getBoolean(PREF_CHECKOUT_TAP, false)

    private fun aggiornaTitoloCheckoutTap(navView: NavigationView = findViewById(R.id.navView)) {
        val stato = getString(if (checkoutTapAbilitato()) R.string.stato_on else R.string.stato_off)
        navView.menu.findItem(R.id.nav_checkout_tap)?.title =
            getString(R.string.nav_checkout_tap_stato, stato)
    }

    private fun mostraDialogCheckoutTap() {
        val opzioni = arrayOf(
            getString(R.string.dialog_checkout_tap_off),
            getString(R.string.dialog_checkout_tap_on)
        )
        val selezione = if (checkoutTapAbilitato()) 1 else 0
        AlertDialog.Builder(this)
            .setTitle(R.string.dialog_checkout_tap_titolo)
            .setSingleChoiceItems(opzioni, selezione) { dialog, which ->
                val nuovoStato = which == 1
                prefs().edit().putBoolean(PREF_CHECKOUT_TAP, nuovoStato).apply()
                adapter.notifyDataSetChanged()
                aggiornaTitoloCheckoutTap()
                Toast.makeText(
                    this,
                    getString(if (nuovoStato) R.string.checkout_tap_attivata else R.string.checkout_tap_disattivata),
                    Toast.LENGTH_SHORT
                ).show()
                dialog.dismiss()
            }
            .setNegativeButton("Annulla", null)
            .show()
    }

    private fun mostraDialogColoriTopic() {
        lifecycleScope.launch {
            val personalList = gruppoId == 0
            val topics = if (personalList) {
                listOf(TopicItem(0, "Lista Personale"))
            } else {
                withContext(Dispatchers.IO) {
                    runCatching { ApiClient.getTopics(gruppoId) }.getOrDefault(emptyList())
                }
            }
            if (topics.isEmpty()) return@launch
            val p = prefs()
            val dp = resources.displayMetrics.density
            val scroll = android.widget.ScrollView(this@MainActivity)
            val layout = android.widget.LinearLayout(this@MainActivity).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                setPadding((16 * dp).toInt(), (8 * dp).toInt(), (16 * dp).toInt(), (8 * dp).toInt())
            }
            scroll.addView(layout)
            topics.forEach { topic ->
                val colorKey = if (personalList) "personal_list_color"
                               else "topic_color_${gruppoId}_${topic.topicId}"
                val row = android.widget.LinearLayout(this@MainActivity).apply {
                    orientation = android.widget.LinearLayout.HORIZONTAL
                    gravity = android.view.Gravity.CENTER_VERTICAL
                    setPadding(0, (10 * dp).toInt(), 0, (10 * dp).toInt())
                }
                val sz = (32 * dp).toInt()
                val dot = android.view.View(this@MainActivity).apply {
                    layoutParams = android.widget.LinearLayout.LayoutParams(sz, sz).also {
                        it.marginEnd = (16 * dp).toInt()
                    }
                    background = android.graphics.drawable.GradientDrawable().apply {
                        shape = android.graphics.drawable.GradientDrawable.OVAL
                        setColor(if (personalList) coloreListaPersonale()
                                 else coloreTopic(gruppoId, topic.topicId, topic.nome))
                    }
                }
                val tvNome = android.widget.TextView(this@MainActivity).apply {
                    text = topic.nome
                    textSize = 16f
                    layoutParams = android.widget.LinearLayout.LayoutParams(
                        0, android.widget.LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                }
                val btnCambia = android.widget.Button(this@MainActivity).apply {
                    text = getString(R.string.cambia)
                    setOnClickListener {
                        val nomi = colorPalette.map { it.second }.toTypedArray()
                        AlertDialog.Builder(this@MainActivity)
                            .setTitle("Colore per ${topic.nome}")
                            .setItems(nomi) { _, idx ->
                                val newColor = colorPalette[idx].first
                                p.edit().putInt(colorKey, newColor).apply()
                                (dot.background as android.graphics.drawable.GradientDrawable).setColor(newColor)
                                if (personalList || topicId == topic.topicId) {
                                    applicaColoreToolbar(gruppoId, topic.nome)
                                }
                            }
                            .show()
                    }
                }
                row.addView(dot)
                row.addView(tvNome)
                row.addView(btnCambia)
                layout.addView(row)
            }
            AlertDialog.Builder(this@MainActivity)
                .setTitle("Colori topic")
                .setView(scroll)
                .setPositiveButton("Chiudi", null)
                .show()
        }
    }

    private fun mostraMenuContestuale(item: SpesaItem, anchor: android.view.View) {
        PopupMenu(this, anchor).apply {
            menuInflater.inflate(R.menu.item_context_menu, menu)
            menu.findItem(R.id.action_elimina_foto).isVisible = item.hasFoto
            menu.findItem(R.id.action_sposta_topic).isVisible = true
            menu.findItem(R.id.action_oggi).title = getString(if (item.oggi) R.string.action_togli_oggi else R.string.action_segna_oggi)
            setOnMenuItemClickListener { menuItem ->
                when (menuItem.itemId) {
                    R.id.action_modifica -> mostraDialogModificaItem(item)
                    R.id.action_add_foto -> mostraDialogSorgenteFoto(item.id)
                    R.id.action_elimina_foto -> eliminaFotoConferma(item)
                    R.id.action_sposta_topic -> mostraDialogSpostaItem(item)
                    R.id.action_unisci -> mostraDialogUnisci(item)
                    R.id.action_disponibile -> toggleDisponibilita(item)
                    R.id.action_oggi -> toggleOggi(item)
                    R.id.action_elimina  -> eliminaConferma(item)
                }
                true
            }
            show()
        }
    }

    private fun mostraMenuSezione(item: SpesaItem, anchor: android.view.View, etichetta: String) {
        val etichetteStato = setOf(
            getString(R.string.separatore_cancellati),
            getString(R.string.separatore_nel_carrello),
            getString(R.string.separatore_non_disponibili)
        )
        if (etichetta in etichetteStato) return // Sezioni di stato, non categorie: nessuna azione di categoria/modello ha senso qui.

        val isModello = etichetta.startsWith("Modello:", ignoreCase = true)
        PopupMenu(this, anchor).apply {
            if (isModello) {
                menu.add(0, 2001, 0, "Aggiungi modello alla lista")
                menu.add(0, 2002, 1, "Elimina modello")
            } else {
                menu.add(0, 2003, 0, "Aggiungi articolo in questa categoria")
            }
            menu.add(0, 2004, 2, "Salva la lista in modello")
            menu.add(0, 2007, 3, "Condividi items categoria")
            menu.add(0, 2010, 4, if (isModello) "Sposta items modello" else "Sposta items categoria")
            setOnMenuItemClickListener { menuItem ->
                when (menuItem.itemId) {
                    2001 -> {
                        val nomeModello = etichetta.removePrefix("Modello:").trim()
                        if (nomeModello.isNotEmpty()) {
                            lifecycleScope.launch {
                                val modelli = withContext(Dispatchers.IO) {
                                    runCatching { ApiClient.getModelli(gruppoId, topicId, userId) }.getOrDefault(emptyList())
                                }
                                val modello = modelli.find { it.nome.equals(nomeModello, ignoreCase = true) }
                                if (modello == null) {
                                    Toast.makeText(this@MainActivity, "Modello non trovato", Toast.LENGTH_SHORT).show()
                                } else {
                                    val ok = withContext(Dispatchers.IO) {
                                        runCatching { ApiClient.richiamaModello(modello.id, gruppoId, topicId, userId) }.getOrDefault(emptyList())
                                    }
                                    if (ok.isNotEmpty()) {
                                        aggiornaLista()
                                        mostraEsitoBreve("Modello aggiunto: ${modello.nome}", true)
                                    }
                                }
                            }
                        }
                    }
                    2002 -> {
                        val nomeModello = etichetta.removePrefix("Modello:").trim()
                        if (nomeModello.isNotEmpty()) {
                            lifecycleScope.launch {
                                val modelli = withContext(Dispatchers.IO) {
                                    runCatching { ApiClient.getModelli(gruppoId, topicId, userId) }.getOrDefault(emptyList())
                                }
                                val modello = modelli.find { it.nome.equals(nomeModello, ignoreCase = true) }
                                if (modello == null) {
                                    Toast.makeText(this@MainActivity, "Modello non trovato", Toast.LENGTH_SHORT).show()
                                } else {
                                    val ok = withContext(Dispatchers.IO) {
                                        runCatching { ApiClient.deleteModello(modello.id, userId) }.getOrDefault(false)
                                    }
                                    if (ok) {
                                        aggiornaLista()
                                        mostraEsitoBreve("Modello eliminato", true)
                                    }
                                }
                            }
                        }
                    }
                    2003 -> {
                        mostraDialogAggiungi(prefilledCategoryName = item.categoriaNome.ifBlank { "" })
                    }
                    2004 -> {
                        mostraDialogSalvaModelloDaSezione(item)
                    }
                    2007 -> {
                        val categoria = item.categoriaNome
                        val elementiCategoria = items.filter { candidato ->
                            !candidato.isBought && !candidato.isDeleted && candidato.disponibile &&
                                if (item.categoriaEffimera) {
                                    candidato.categoriaEffimera &&
                                        candidato.categoriaNome.equals(categoria, ignoreCase = true)
                                } else {
                                    !candidato.categoriaEffimera && candidato.categoriaId == item.categoriaId
                                }
                        }
                        val nomeGruppo = tvGruppo.text.toString().trimEnd('▾', ' ').trim()
                        val nomeTopic = tvTopic.text.toString().trimEnd('▾', ' ').trim()
                        condividiItems(
                            titolo = "🛒 Categoria: $etichetta",
                            subject = "Lista spesa: $etichetta",
                            gruppo = nomeGruppo,
                            topic = nomeTopic,
                            elementi = elementiCategoria.map(::shareItem)
                        )
                    }
                    2010 -> {
                        val elementiDaSpostare = if (isModello) {
                            val nomeModello = etichetta.removePrefix("Modello:").trim()
                            items.filter { candidato ->
                                !candidato.isBought && !candidato.isDeleted && candidato.disponibile &&
                                    candidato.categoriaNome.equals("Modello: $nomeModello", ignoreCase = true)
                            }
                        } else {
                            items.filter { candidato ->
                                !candidato.isBought && !candidato.isDeleted && candidato.disponibile &&
                                    if (item.categoriaEffimera) {
                                        candidato.categoriaEffimera &&
                                            candidato.categoriaNome.equals(item.categoriaNome, ignoreCase = true)
                                    } else {
                                        !candidato.categoriaEffimera && candidato.categoriaId == item.categoriaId
                                    }
                            }
                        }
                        mostraDialogSpostaItems(
                            itemIds = elementiDaSpostare.map { it.id },
                            titolo = if (isModello) "Sposta items modello" else "Sposta items categoria",
                            contesto = if (isModello) etichetta else item.categoriaNome.ifBlank { etichetta }
                        )
                    }
                }
                true
            }
            show()
        }
    }

    private fun mostraMenuTopic(item: SpesaItem, anchor: android.view.View) {
        val notificheAttive = notificheOperazioniPerGruppo[item.gruppoId] ?: true
        PopupMenu(this, anchor).apply {
            menu.add(0, 2005, 0, "Notifiche al gruppo (${if (notificheAttive) "ON" else "OFF"})")
            menu.add(0, 2006, 1, "Cambia colore topic")
            menu.add(0, 2008, 2, "Condividi items topic")
            menu.add(0, 2009, 3, "Aggiungi un articolo qui")
            menu.add(0, 2011, 4, "Sposta tutti gli item del topic")
            setOnMenuItemClickListener { menuItem ->
                when (menuItem.itemId) {
                    2005 -> {
                        lifecycleScope.launch {
                            val nuovoStato = !notificheAttive
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { ApiClient.setNotificheGruppo(item.gruppoId, userId, nuovoStato) }
                                    .getOrDefault(false)
                            }
                            if (ok) {
                                notificheOperazioniPerGruppo[item.gruppoId] = nuovoStato
                                adapter.notifyDataSetChanged()
                                mostraEsitoBreve("Notifiche al gruppo: ${if (nuovoStato) "ON" else "OFF"}", true)
                            } else {
                                mostraEsitoBreve("Impossibile aggiornare le notifiche del gruppo", false)
                            }
                        }
                    }
                    2006 -> mostraDialogColoreTopic(item)
                    2008 -> {
                        val elementiTopic = items.filter { candidato ->
                            candidato.gruppoId == item.gruppoId && candidato.topicId == item.topicId &&
                                !candidato.isBought && !candidato.isDeleted && candidato.disponibile
                        }
                        val nomeTopic = item.nomeTopic.ifBlank {
                            item.nomeContesto.substringAfter(" • ", "Principale")
                        }
                        condividiItems(
                            titolo = "🛒 Lista spesa: ${item.nomeGruppo}",
                            subject = "Lista spesa: ${item.nomeGruppo}",
                            topic = nomeTopic,
                            elementi = elementiTopic.map(::shareItem)
                        )
                    }
                    2009 -> mostraDialogAggiungi(
                        destinazionePreselezionata = AddDestination(
                            item.gruppoId,
                            item.topicId,
                            item.nomeContesto
                        )
                    )
                    2011 -> {
                        val elementiTopic = items.filter { candidato ->
                            candidato.gruppoId == item.gruppoId && candidato.topicId == item.topicId &&
                                !candidato.isBought && !candidato.isDeleted && candidato.disponibile
                        }
                        mostraDialogSpostaItems(
                            itemIds = elementiTopic.map { it.id },
                            titolo = "Sposta topic",
                            contesto = item.nomeTopic.ifBlank { item.nomeContesto.substringAfter(" • ", "Principale") }
                        )
                    }
                }
                true
            }
            show()
        }
    }

    private fun mostraDialogColoreTopic(item: SpesaItem) {
        val topicNome = item.nomeTopic.ifBlank { item.nomeContesto.substringAfter(" • ", "Principale") }
        val colorKey = "topic_color_${item.gruppoId}_${item.topicId}"
        AlertDialog.Builder(this)
            .setTitle("Colore per $topicNome")
            .setItems(colorPalette.map { it.second }.toTypedArray()) { _, index ->
                val color = colorPalette[index].first
                prefs().edit().putInt(colorKey, color).apply()
                if (item.gruppoId == gruppoId && item.topicId == topicId) {
                    applicaColoreToolbar(item.gruppoId, topicNome)
                }
                adapter.notifyDataSetChanged()
            }
            .show()
    }

    private fun mostraDialogModificaItem(item: SpesaItem) {
        lifecycleScope.launch {
            val categorie = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getCategorie(item.gruppoId, item.topicId, userId) }.getOrDefault(emptyList())
            }
            val opzioni = opzioniCategoria(categorie)
            val input = EditText(this@MainActivity).apply {
                setText(item.nome)
                setSelection(text.length)
                setPadding(48, 16, 48, 16)
            }
            val spinner = android.widget.Spinner(this@MainActivity).apply {
                adapter = ArrayAdapter(
                    this@MainActivity,
                    android.R.layout.simple_spinner_item,
                    opzioni.map { it.label }
                ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
                setSelection(opzioni.indexOfFirst { option ->
                    if (item.categoriaEffimera) {
                        option.effimera && option.nome.equals(item.categoriaNome, ignoreCase = true)
                    } else {
                        option.id == item.categoriaId.takeIf { it > 0 }
                    }
                }.takeIf { it >= 0 } ?: 0)
            }
            val container = android.widget.LinearLayout(this@MainActivity).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                setPadding(48, 16, 48, 16)
                addView(input)
                addView(TextView(this@MainActivity).apply {
                    text = getString(R.string.categoria)
                    setPadding(0, 16, 0, 8)
                })
                addView(spinner)
            }
            val dialog = AlertDialog.Builder(this@MainActivity)
                .setTitle(R.string.modifica_articolo)
                .setView(container)
                .setPositiveButton(R.string.salva, null)
                .setNegativeButton(R.string.annulla, null)
                .create()
            dialog.setOnShowListener {
                dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                    val nome = input.text.toString().trim()
                    if (nome.isEmpty()) input.error = getString(R.string.testo_vuoto)
                    else {
                        val categoriaSelezionata = opzioni[spinner.selectedItemPosition]
                        val nomePayload = if (categoriaSelezionata.effimera) {
                            nomeConCategoriaEffimera(nome, categoriaSelezionata.nome)
                        } else {
                            nome
                        }
                        dialog.dismiss()
                        lifecycleScope.launch {
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { ApiClient.updateItem(item.id, nomePayload, userId, categoriaSelezionata.id) }.getOrDefault(false)
                            }
                            if (ok) aggiornaLista()
                            else Toast.makeText(this@MainActivity, getString(R.string.modifica_non_riuscita), Toast.LENGTH_SHORT).show()
                        }
                    }
                }
            }
            dialog.show()
        }
    }

    private fun eliminaFotoConferma(item: SpesaItem) {
        AlertDialog.Builder(this)
            .setTitle(R.string.elimina_foto)
            .setMessage(getString(R.string.conferma_eliminazione_foto, item.nome))
            .setPositiveButton(R.string.elimina) { _, _ ->
                lifecycleScope.launch {
                    val ok = withContext(Dispatchers.IO) {
                        runCatching { ApiClient.deleteFoto(item.id, userId) }.getOrDefault(false)
                    }
                    if (ok) aggiornaLista()
                    else Toast.makeText(this@MainActivity, getString(R.string.eliminazione_foto_non_riuscita), Toast.LENGTH_SHORT).show()
                }
            }
            .setNegativeButton("Annulla", null)
            .show()
    }

    // Unisce articoli doppi della stessa lista: si scelgono gli altri, il server mostra il risultato, si conferma.
    private fun mostraDialogUnisci(item: SpesaItem) {
        val altri = items.filter { it.id != item.id && it.gruppoId == item.gruppoId && it.topicId == item.topicId && it.nome.isNotBlank() }
        if (altri.isEmpty()) {
            Toast.makeText(this, R.string.unisci_nessun_altro, Toast.LENGTH_SHORT).show()
            return
        }
        val scelti = BooleanArray(altri.size)
        val dialog = AlertDialog.Builder(this)
            .setTitle(getString(R.string.unisci_con, item.nome))
            .setMultiChoiceItems(altri.map { it.nome }.toTypedArray(), scelti) { d, index, checked ->
                scelti[index] = checked
                (d as AlertDialog).getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = scelti.any { it }
            }
            .setPositiveButton(R.string.unisci) { _, _ ->
                anteprimaUnione(item, altri.filterIndexed { index, _ -> scelti[index] })
            }
            .setNegativeButton(R.string.annulla, null)
            .show()
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = false
    }

    private fun anteprimaUnione(base: SpesaItem, altri: List<SpesaItem>) {
        val ids = listOf(base.id) + altri.map { it.id }
        lifecycleScope.launch {
            val anteprima = withContext(Dispatchers.IO) {
                runCatching { ApiClient.unisciArticoli(base.gruppoId, userId, ids, anteprima = true) }
            }
            anteprima.onFailure {
                Toast.makeText(this@MainActivity, it.message ?: getString(R.string.errore_generico), Toast.LENGTH_LONG).show()
            }.onSuccess { r ->
                val parti = listOfNotNull(
                    if (r.gtin.isNotBlank()) getString(R.string.unisci_barcode, r.gtin) else getString(R.string.unisci_nessun_barcode),
                    getString(R.string.unisci_link).takeIf { r.linkUrl.isNotBlank() },
                    getString(R.string.unisci_foto).takeIf { r.foto },
                    getString(R.string.unisci_categoria).takeIf { r.hasCategoria }
                )
                val nomeInput = EditText(this@MainActivity).apply { setText(r.nome); setSelectAllOnFocus(true) }
                AlertDialog.Builder(this@MainActivity)
                    .setTitle(R.string.unisci_titolo)
                    .setMessage(getString(R.string.unisci_riepilogo, parti.joinToString(" · ")))
                    .setView(nomeInput)
                    .setPositiveButton(R.string.unisci) { _, _ ->
                        val nome = nomeInput.text.toString().trim().ifBlank { r.nome }
                        lifecycleScope.launch {
                            val esito = withContext(Dispatchers.IO) {
                                runCatching { ApiClient.unisciArticoli(base.gruppoId, userId, ids, nome = nome) }
                            }
                            esito.onSuccess {
                                mostraEsitoBreve(getString(R.string.unisci_fatto), true)
                                aggiornaLista()
                            }.onFailure {
                                Toast.makeText(this@MainActivity, it.message ?: getString(R.string.errore_generico), Toast.LENGTH_LONG).show()
                            }
                        }
                    }
                    .setNegativeButton(R.string.annulla, null)
                    .show()
            }
        }
    }

    private fun mostraDialogSpostaItem(item: SpesaItem) {
        mostraDialogSpostaItems(
            itemIds = listOf(item.id),
            titolo = getString(R.string.sposta_topic),
            contesto = item.nome
        )
    }

    private fun mostraDialogSpostaItems(itemIds: List<Int>, titolo: String, contesto: String) {
        val validIds = itemIds.distinct().filter { it > 0 }
        if (validIds.isEmpty()) {
            Toast.makeText(this, getString(R.string.nessun_articolo_selezionato), Toast.LENGTH_SHORT).show()
            return
        }

        lifecycleScope.launch {
            val destinazioni = withContext(Dispatchers.IO) {
                runCatching {
                    val gruppi = ApiClient.getGruppiTyped(userId).filter { it.id != 0 }
                    buildList {
                        if (gruppoId != 0 || topicId != 0) {
                            add(AddDestination(0, 0, "Lista Personale"))
                        }
                        gruppi.forEach { gruppo ->
                            val topics = ApiClient.getTopics(gruppo.id)
                            topics.forEach { topic ->
                                val sameCurrent = (gruppo.id == gruppoId && topic.topicId == topicId)
                                if (!sameCurrent) {
                                    add(AddDestination(gruppo.id, topic.topicId, "${gruppo.nome}: ${topic.nome}"))
                                }
                            }
                        }
                    }
                }.getOrDefault(emptyList())
            }
            if (destinazioni.isEmpty()) {
                Toast.makeText(this@MainActivity, getString(R.string.nessun_altro_gruppo_topic), Toast.LENGTH_SHORT).show()
                return@launch
            }
            AlertDialog.Builder(this@MainActivity)
                .setTitle(titolo)
                .setItems(destinazioni.map { it.label }.toTypedArray()) { _, index ->
                    val target = destinazioni[index]
                    lifecycleScope.launch {
                        val total = validIds.size
                        var spostati = 0
                        validIds.forEach { itemId ->
                            val ok = withContext(Dispatchers.IO) {
                                runCatching { ApiClient.moveItem(itemId, target.gruppoId, target.topicId, userId) }.getOrDefault(false)
                            }
                            if (ok) spostati++
                        }

                        if (spostati == total && total > 0) {
                            aggiornaLista()
                            mostraEsitoBreve("Spostati $spostati articoli in ${target.label}", true)
                        } else {
                            Toast.makeText(this@MainActivity, "Spostati $spostati di $total articoli", Toast.LENGTH_SHORT).show()
                            aggiornaLista()
                        }
                    }
                }
                .show()
        }
    }

    private fun mostraDialogSorgenteFoto(itemId: Int) {
        pendingFotoItemId = itemId
        pendingNuovoArticolo = null
        mostraDialogSorgenteFoto()
    }

    private fun mostraDialogSorgenteFotoNuovo(testo: String, destinazione: AddDestination) {
        pendingFotoItemId = 0
        pendingNuovoArticolo = testo
        pendingNuovoGruppoId = destinazione.gruppoId
        pendingNuovoTopicId = destinazione.topicId
        mostraDialogSorgenteFoto()
    }

    private fun mostraDialogSorgenteFoto() {
        AlertDialog.Builder(this)
            .setTitle(R.string.aggiungi_foto)
            .setItems(arrayOf(
                getString(R.string.fotocamera),
                getString(R.string.galleria)
            )) { _, which ->
                when (which) {
                    0 -> requestCameraPermission.launch(android.Manifest.permission.CAMERA)
                    1 -> pickImageLauncher.launch("image/*")
                }
            }
            .show()
    }

    private fun gestisciFotoSelezionata(uri: Uri) {
        val nuovoArticolo = pendingNuovoArticolo
        val itemId = pendingFotoItemId
        val nuovoGruppoId = pendingNuovoGruppoId
        val nuovoTopicId = pendingNuovoTopicId
        pendingNuovoArticolo = null
        pendingFotoItemId = 0
        pendingNuovoGruppoId = 0
        pendingNuovoTopicId = 0
        if (nuovoArticolo != null) aggiungiItemConFoto(nuovoArticolo, uri, nuovoGruppoId, nuovoTopicId)
        else if (itemId != 0) uploadFotoFromUri(uri, itemId)
    }

    private fun launchCamera() {
        val file = File(cacheDir, "foto_tmp_${System.currentTimeMillis()}.jpg")
        cameraImageUri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
        takePhotoLauncher.launch(cameraImageUri)
    }

    private fun uploadFotoFromUri(uri: Uri, itemId: Int) {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val bytes = contentResolver.openInputStream(uri)?.readBytes()
                        ?: throw Exception("Impossibile leggere l'immagine")
                    ApiClient.uploadFoto(itemId, userId, bytes)
                }
            }
            result.onSuccess { aggiornaLista() }
                  .onFailure { e ->
                      val testo = if (e is ApiClient.FotoNonDisponibile) e.message else getString(R.string.errore_upload_foto)
                      Toast.makeText(this@MainActivity, testo, Toast.LENGTH_LONG).show()
                  }
        }
    }

    private fun apriFoto(item: SpesaItem) {
        startActivity(android.content.Intent(this, FotoActivity::class.java).apply {
            putExtra(FotoActivity.EXTRA_ITEM_ID, item.id)
            putExtra(FotoActivity.EXTRA_NOME, item.nome)
        })
    }

    private fun apriLinkArticolo(item: SpesaItem) {
        val raw = item.linkUrl.trim()
        if (raw.isEmpty()) {
            Toast.makeText(this, getString(R.string.link_non_disponibile), Toast.LENGTH_SHORT).show()
            return
        }

        lifecycleScope.launch {
            val preview = withContext(Dispatchers.IO) {
                ApiClient.resolveSharedProductPreview(raw)
            }

            if (preview != null) {
                mostraPreviewYuka(preview.title, preview.imageUrl, raw)
            } else {
                apriBrowserFallback(raw)
            }
        }
    }

    private fun mostraPreviewYuka(title: String, imageUrl: String?, linkUrl: String) {
        val pad = (20 * resources.displayMetrics.density).toInt()
        val container = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            setPadding(pad, pad, pad, pad)
        }

        val image = ImageView(this).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                (220 * resources.displayMetrics.density).toInt()
            )
            scaleType = ImageView.ScaleType.CENTER_CROP
            contentDescription = title
        }
        if (!imageUrl.isNullOrBlank()) {
            image.load(imageUrl)
        }

        val titleView = TextView(this).apply {
            text = title
            textSize = 18f
            setTextColor(Color.BLACK)
            val topPad = (12 * resources.displayMetrics.density).toInt()
            setPadding(0, topPad, 0, 0)
            gravity = Gravity.CENTER_HORIZONTAL
        }

        container.addView(image)
        container.addView(titleView)

        AlertDialog.Builder(this)
            .setView(container)
            .setPositiveButton(R.string.apri) { _, _ -> apriBrowserFallback(linkUrl) }
            .setNegativeButton(R.string.chiudi_dialog, null)
            .show()
    }

    private fun apriBrowserFallback(url: String) {
        val safeUrl = if (url.startsWith("http://", ignoreCase = true) || url.startsWith("https://", ignoreCase = true)) {
            url
        } else {
            "https://$url"
        }

        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(safeUrl))
        runCatching { startActivity(intent) }
            .onFailure { Toast.makeText(this, "Impossibile aprire il link", Toast.LENGTH_SHORT).show() }
    }

    /** Un articolo preso che prima non lo era (sulla stessa lista) segnala che qualcuno sta facendo la spesa. */
    private fun notaSpunte(nuovi: List<SpesaItem>) {
        val lista = "$vistaAttuale:$gruppoId:$topicId"
        val presi = nuovi.filter { it.isBought }.map { it.id }.toSet()
        if (lista == listaVista && (presi - presiVisti).isNotEmpty()) ultimaSpunta = SystemClock.elapsedRealtime()
        listaVista = lista
        presiVisti = presi
    }

    private fun aggiornaLista() {
        ultimoAggiornamento = SystemClock.elapsedRealtime()
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    when (vistaAttuale) {
                        "oggi"  -> ApiClient.getOggi(userId)
                        "tutti" -> ApiClient.getTutti(userId)
                        "miei"  -> ApiClient.getMiei(userId)
                        else    -> ApiClient.getLista(gruppoId, topicId, userId)
                    }
                }
            }
            result.onSuccess { nuovi ->
                notaSpunte(nuovi)
                items.clear()
                items.addAll(nuovi)
                adapter.notifyDataSetChanged()
                recyclerView.post { ripristinaStatoSwipeVisibile() }
                aggiornaConteggiDrawer()
            }.onFailure {
                Toast.makeText(this@MainActivity, getString(R.string.connessione_fallita, it.message ?: ""), Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun ripristinaStatoSwipeVisibile() {
        repeat(recyclerView.childCount) { index ->
            recyclerView.getChildAt(index).apply {
                translationX = 0f
                alpha = 1f
            }
        }
        recyclerView.invalidateItemDecorations()
        recyclerView.invalidate()
    }

    // Usato da ChecklistSheet per aggiornare la lista principale dopo un toggle
    fun refreshLista() = aggiornaLista()

    private fun aggiornaConteggiDrawer() {
        if (userId == 0) return
        lifecycleScope.launch {
            val conteggi = withContext(Dispatchers.IO) {
                runCatching { ApiClient.getConteggiListe(userId) }.getOrNull()
            } ?: return@launch
            navConteggi = conteggi
            applicaBadgeDrawer()
        }
    }

    // ---------- drawer: viste + elenco gruppi/topic (come la sidebar della PWA) ----------

    private data class NavDest(val gruppoId: Int, val topicId: Int)

    private var navStruttura: List<Pair<GruppoItem, List<TopicItem>>> = emptyList()
    private var navConteggi: ApiClient.ConteggiListe? = null
    private val navDest = mutableMapOf<Int, NavDest>()
    private val navBadge = mutableMapOf<String, TextView>()

    private fun dpPx(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun nuovoBadge(): TextView = TextView(this).apply {
        textSize = 12f
        setTextColor(Color.parseColor("#1F5AA6"))
        setPadding(dpPx(8), dpPx(1), dpPx(8), dpPx(1))
        background = android.graphics.drawable.GradientDrawable().apply {
            setColor(Color.parseColor("#E1EBF7"))
            cornerRadius = dpPx(10).toFloat()
        }
        visibility = android.view.View.GONE
    }

    /** Il NavigationView allunga l'actionView in altezza: il badge sta in un contenitore e resta centrato. */
    private fun contenitoreBadge(b: TextView): android.view.View =
        android.widget.FrameLayout(this).apply {
            addView(b, android.widget.FrameLayout.LayoutParams(
                android.widget.FrameLayout.LayoutParams.WRAP_CONTENT,
                android.widget.FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER_VERTICAL
            ))
        }

    private fun testoDrawer(testo: String): CharSequence {
        val sp = android.text.SpannableString(testo)
        sp.setSpan(android.text.style.StyleSpan(android.graphics.Typeface.BOLD), 0, sp.length, 0)
        val ta = obtainStyledAttributes(intArrayOf(android.R.attr.textColorPrimary))
        val colore = ta.getColor(0, Color.BLACK)
        ta.recycle()
        sp.setSpan(android.text.style.ForegroundColorSpan(colore), 0, sp.length, 0)
        return sp
    }

    private fun preparaDrawerGruppi(navView: NavigationView) {
        val menu = navView.menu
        menu.findItem(R.id.nav_viste)?.title = testoDrawer(getString(R.string.nav_viste))
        listOf("oggi" to R.id.nav_oggi, "tutti" to R.id.nav_tutti, "miei" to R.id.nav_miei).forEach { (k, id) ->
            val b = nuovoBadge()
            navBadge[k] = b
            menu.findItem(id)?.actionView = contenitoreBadge(b)
        }
    }

    private fun impostaBadge(chiave: String, n: Int?) {
        val b = navBadge[chiave] ?: return
        if (n == null) { b.visibility = android.view.View.GONE; return }
        b.text = n.toString()
        b.visibility = android.view.View.VISIBLE
    }

    private fun applicaBadgeDrawer() {
        val c = navConteggi ?: return
        impostaBadge("oggi", c.oggi)
        impostaBadge("tutti", c.tutti)
        impostaBadge("miei", c.miei)
        navDest.values.forEach { d ->
            val chiave = "${d.gruppoId}:${d.topicId}"
            impostaBadge(chiave, c.liste[chiave] ?: 0)
        }
    }

    private fun aggiornaStrutturaDrawer() {
        if (userId == 0) return
        lifecycleScope.launch {
            val struttura = withContext(Dispatchers.IO) {
                runCatching {
                    val gruppi = ApiClient.getGruppiTyped(userId)
                    val tutti = if (gruppi.any { it.id == 0 }) gruppi
                                else listOf(GruppoItem(0, "Lista Personale", null)) + gruppi
                    tutti.map { g -> g to (if (g.id == 0) emptyList() else ApiClient.getTopics(g.id)) }
                }.getOrNull()
            } ?: return@launch
            if (struttura == navStruttura) return@launch
            navStruttura = struttura
            ricostruisciDrawerGruppi()
            applicaBadgeDrawer()
            evidenziaVoceDrawer()
        }
    }

    private fun ricostruisciDrawerGruppi() {
        val menu = findViewById<NavigationView>(R.id.navView).menu
        val gruppoDyn = 9001
        menu.removeGroup(gruppoDyn)
        navDest.clear()
        navBadge.keys.removeAll { it.contains(':') }
        var idx = 0
        var ordine = 200
        fun voce(m: android.view.Menu, dest: NavDest, titolo: CharSequence, ord: Int) {
            val it = m.add(gruppoDyn, 50000 + idx++, ord, titolo)
            it.isCheckable = true
            navDest[it.itemId] = dest
            val b = nuovoBadge()
            navBadge["${dest.gruppoId}:${dest.topicId}"] = b
            it.actionView = contenitoreBadge(b)
        }
        navStruttura.forEach { (g, topics) ->
            val ts = topics.ifEmpty { listOf(TopicItem(0, "Principale")) }
            if (ts.size == 1) {
                voce(menu, NavDest(g.id, ts[0].topicId), testoDrawer(g.nome), ordine++)
            } else {
                val sub = menu.addSubMenu(gruppoDyn, 50000 + idx++, ordine++, testoDrawer(g.nome))
                ts.forEachIndexed { i, t -> voce(sub, NavDest(g.id, t.topicId),
                    android.text.SpannableString(t.nome).apply {
                        setSpan(android.text.style.LeadingMarginSpan.Standard(dpPx(20)), 0, length, 0)
                    }, i) }
            }
        }
    }

    private fun evidenziaVoceDrawer() {
        val navView = findViewById<NavigationView>(R.id.navView)
        val id = when (vistaAttuale) {
            "oggi" -> R.id.nav_oggi
            "tutti" -> R.id.nav_tutti
            "miei" -> R.id.nav_miei
            else -> (navDest.entries.firstOrNull { it.value == NavDest(gruppoId, topicId) }
                ?: navDest.entries.firstOrNull { it.value.gruppoId == gruppoId })?.key
        }
        if (id != null) navView.setCheckedItem(id)
    }

    private fun selezionaContestoDaListaGlobale(item: SpesaItem) {
        prefs().edit()
            .putInt("gruppo_id", item.gruppoId)
            .putInt("topic_id", item.topicId)
            .apply()
        vistaAttuale = ""
        evidenziaVoceDrawer()
        aggiornaLista()
        caricaInfoGruppo()
        invalidateOptionsMenu()
        Toast.makeText(this, getString(R.string.contesto_format, item.nomeContesto), Toast.LENGTH_SHORT).show()
    }

    private fun toggleItem(item: SpesaItem) {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { ApiClient.toggleItem(item.gruppoId, item.id, userId, !item.isBought) }
            }
            result.onSuccess { giaPreso ->
                ultimaSpunta = SystemClock.elapsedRealtime()
                if (giaPreso != null) {
                    Toast.makeText(this@MainActivity, getString(R.string.gia_preso_da, giaPreso), Toast.LENGTH_LONG).show()
                }
                aggiornaLista()
            }
                  .onFailure { Toast.makeText(this@MainActivity, getString(R.string.errore_toggle), Toast.LENGTH_SHORT).show() }
        }
    }

    private fun cambiaAutore(item: SpesaItem, prendi: Boolean) {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching { ApiClient.cambiaAutore(item.gruppoId, item.id, userId, prendi) }
            }
            result.onSuccess { giaPreso ->
                if (giaPreso != null) {
                    Toast.makeText(this@MainActivity, getString(R.string.gia_preso_da, giaPreso), Toast.LENGTH_LONG).show()
                }
                aggiornaLista()
            }
                  .onFailure { Toast.makeText(this@MainActivity, getString(R.string.errore_toggle), Toast.LENGTH_SHORT).show() }
        }
    }

    private fun eliminaConferma(item: SpesaItem) {
        val titolo = if (item.deleted) getString(R.string.ripristina_articolo) else getString(R.string.cancella_articolo)
        val messaggio = if (item.deleted) {
            getString(R.string.ripristinare_articolo, item.nome)
        } else {
            getString(R.string.cancellare_articolo, item.nome)
        }
        AlertDialog.Builder(this)
            .setTitle(titolo)
            .setMessage(messaggio)
            .setPositiveButton(if (item.deleted) R.string.ripristina else R.string.cancella) { _, _ ->
                if (item.deleted) restoreItem(item) else eliminaItem(item)
            }
            .setNegativeButton(R.string.annulla, null)
            .show()
    }

    private fun eliminaItem(item: SpesaItem) {
        lifecycleScope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching { ApiClient.deleteItem(item.gruppoId, item.id, userId) }.getOrDefault(false)
            }
            if (ok) {
                aggiornaLista()
                mostraEsitoBreve(getString(R.string.articolo_cancellato), true)
            } else {
                Toast.makeText(this@MainActivity, getString(R.string.cancellazione_non_riuscita), Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun restoreItem(item: SpesaItem) {
        lifecycleScope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching { ApiClient.restoreItem(item.gruppoId, item.id, userId) }.getOrDefault(false)
            }
            if (ok) {
                aggiornaLista()
                mostraEsitoBreve(getString(R.string.articolo_ripristinato), true)
            } else {
                Toast.makeText(this@MainActivity, getString(R.string.ripristino_non_riuscito), Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun toggleDeleteItem(item: SpesaItem) {
        if (item.deleted) restoreItem(item)
        else eliminaItem(item)
    }

    private fun toggleDisponibilita(item: SpesaItem) {
        lifecycleScope.launch {
            val nuovoValore = !item.disponibile
            val ok = withContext(Dispatchers.IO) {
                runCatching { ApiClient.setDisponibile(item.gruppoId, item.id, userId, nuovoValore) }.getOrDefault(false)
            }
            if (ok) {
                aggiornaLista()
                mostraEsitoBreve(
                    if (nuovoValore) getString(R.string.status_articolo_disponibile)
                    else getString(R.string.status_articolo_non_disponibile),
                    true
                )
            } else {
                Toast.makeText(this@MainActivity, getString(R.string.aggiornamento_disponibilita_non_riuscito), Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun toggleOggi(item: SpesaItem) {
        lifecycleScope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching { ApiClient.setOggi(item.gruppoId, item.id, userId, !item.oggi) }.getOrDefault(false)
            }
            if (ok) aggiornaLista()
            else Toast.makeText(this@MainActivity, getString(R.string.aggiornamento_oggi_non_riuscito), Toast.LENGTH_SHORT).show()
        }
    }

    private fun mostraDialogAggiungi(
        prefilledText: String? = null,
        prefilledLink: String? = null,
        productPreview: ApiClient.ProductPreview? = null,
        prefilledGtin: String? = null,
        prefilledCategoryName: String? = null,
        destinazionePreselezionata: AddDestination? = null
    ) {
        lifecycleScope.launch {
            val destinazioni = withContext(Dispatchers.IO) {
                runCatching {
                    val gruppi = ApiClient.getGruppiTyped(userId).filter { it.id != 0 }
                    buildList {
                        add(AddDestination(0, 0, getString(R.string.lista_personale)))
                        gruppi.forEach { gruppo ->
                            ApiClient.getTopics(gruppo.id).forEach { topic ->
                                add(AddDestination(
                                    gruppo.id,
                                    topic.topicId,
                                    "${gruppo.nome}: ${topic.nome}"
                                ))
                            }
                        }
                    }
                }
            }.getOrElse {
                Toast.makeText(this@MainActivity, getString(R.string.impossibile_caricare_destinazioni), Toast.LENGTH_SHORT).show()
                return@launch
            }

            val input = EditText(this@MainActivity).apply {
                hint = getString(R.string.esempio_articolo)
                if (!prefilledText.isNullOrBlank()) {
                    setText(prefilledText)
                    setSelection(text.length)
                }
                setPadding(0, 16, 0, 16)
            }
            val destinazioneIniziale = destinazionePreselezionata?.takeIf { preselezionata ->
                destinazioni.any {
                    it.gruppoId == preselezionata.gruppoId && it.topicId == preselezionata.topicId
                }
            }
            val destinazioneCategorie = destinazioneIniziale ?: AddDestination(gruppoId, topicId, "")
            val categoriaSpinner = android.widget.Spinner(this@MainActivity)
            val categorieBase = withContext(Dispatchers.IO) {
                runCatching {
                    ApiClient.getCategorie(
                        destinazioneCategorie.gruppoId,
                        destinazioneCategorie.topicId,
                        userId
                    )
                }.getOrDefault(emptyList())
            }
            val opzioniCategoria = opzioniCategoria(categorieBase)
            categoriaSpinner.adapter = ArrayAdapter(
                this@MainActivity,
                android.R.layout.simple_spinner_item,
                opzioniCategoria.map { it.label }
            ).also { it.setDropDownViewResource(android.R.layout.simple_spinner_dropdown_item) }
            val categoriaDefaultIndex = if (!prefilledCategoryName.isNullOrBlank()) {
                opzioniCategoria.indexOfFirst { it.nome.equals(prefilledCategoryName.trim(), ignoreCase = true) || it.label.equals(prefilledCategoryName.trim(), ignoreCase = true) }
            } else {
                0
            }
            if (categoriaDefaultIndex >= 0) {
                categoriaSpinner.setSelection(categoriaDefaultIndex)
            }
            val radioGroup = android.widget.RadioGroup(this@MainActivity).apply {
                orientation = android.widget.RadioGroup.VERTICAL
            }
            val currentIndex = destinazioni.indexOfFirst {
                it.gruppoId == destinazioneCategorie.gruppoId &&
                    it.topicId == destinazioneCategorie.topicId
            }.takeIf { it >= 0 } ?: 0
            destinazioni.forEachIndexed { index, destinazione ->
                radioGroup.addView(android.widget.RadioButton(this@MainActivity).apply {
                    id = android.view.View.generateViewId()
                    text = destinazione.label
                    tag = index
                    isChecked = index == currentIndex
                })
            }
            val dp = resources.displayMetrics.density
            val scanButton = com.google.android.material.button.MaterialButton(this@MainActivity).apply {
                text = getString(R.string.scansiona_prodotto)
                isAllCaps = false
                visibility = if (BuildConfig.PRODUCT_SCAN_ENABLED) android.view.View.VISIBLE else android.view.View.GONE
            }
            val content = android.widget.LinearLayout(this@MainActivity).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                setPadding((24 * dp).toInt(), 0, (24 * dp).toInt(), 0)
                addView(input)
                addView(TextView(this@MainActivity).apply {
                    text = getString(R.string.categoria)
                    textSize = 14f
                    setPadding(0, 0, 0, (4 * dp).toInt())
                })
                addView(categoriaSpinner)
                productPreview?.let { preview ->
                    addView(TextView(this@MainActivity).apply {
                        text = productPreviewText(preview)
                        textSize = 14f
                        setPadding(0, (8 * dp).toInt(), 0, (8 * dp).toInt())
                    })
                }
                addView(scanButton)
                addView(TextView(this@MainActivity).apply {
                    text = getString(R.string.destinazione)
                    textSize = 14f
                    setPadding(0, (8 * dp).toInt(), 0, (4 * dp).toInt())
                })
                addView(android.widget.ScrollView(this@MainActivity).apply {
                    addView(radioGroup)
                }, android.widget.LinearLayout.LayoutParams(
                    android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                    0,
                    1f
                ))
            }
            // Altezza massima delle destinazioni: 280dp, ma si restringe quando appare la tastiera
            val contentWrapper = object : android.widget.FrameLayout(this@MainActivity) {
                override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                    val fixedChildren = (0 until content.childCount - 1).sumOf { i ->
                        val child = content.getChildAt(i)
                        if (child.visibility == android.view.View.GONE) 0 else {
                            child.measure(widthMeasureSpec, android.view.View.MeasureSpec.UNSPECIFIED)
                            child.measuredHeight
                        }
                    }
                    val maxHeight = fixedChildren + (280 * dp).toInt()
                    val available = android.view.View.MeasureSpec.getSize(heightMeasureSpec)
                    val target = if (android.view.View.MeasureSpec.getMode(heightMeasureSpec) == android.view.View.MeasureSpec.UNSPECIFIED) {
                        maxHeight
                    } else {
                        minOf(maxHeight, available)
                    }
                    super.onMeasure(
                        widthMeasureSpec,
                        android.view.View.MeasureSpec.makeMeasureSpec(target, android.view.View.MeasureSpec.EXACTLY)
                    )
                }
            }.apply { addView(content) }
            val dlg = AlertDialog.Builder(this@MainActivity)
                .setTitle(R.string.aggiungi_articoli)
                .setView(contentWrapper)
                .setPositiveButton(R.string.aggiungi, null)
                .setNeutralButton(R.string.con_foto, null)
                .setNegativeButton(R.string.annulla, null)
                .create()
            dlg.window?.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
            fun destinazioneSelezionata(): AddDestination {
                val radio = radioGroup.findViewById<android.widget.RadioButton>(radioGroup.checkedRadioButtonId)
                return destinazioni[radio.tag as Int]
            }
            dlg.setOnShowListener {
                scanButton.setOnClickListener {
                    dlg.dismiss()
                    avviaScansioneProdotto()
                }
                dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                    val testo = input.text.toString().trim()
                    if (testo.isEmpty()) {
                        input.error = getString(R.string.inserisci_almeno_un_articolo)
                    } else {
                        dlg.dismiss()
                        val categoriaSelezionata = opzioniCategoria[categoriaSpinner.selectedItemPosition]
                        val testoPayload = if (categoriaSelezionata.effimera) {
                            nomeConCategoriaEffimera(testo, categoriaSelezionata.nome)
                        } else {
                            testo
                        }
                        aggiungiItem(
                            testoPayload,
                            destinazioneSelezionata(),
                            prefilledLink,
                            categoriaSelezionata.id,
                            productPreview?.barcode ?: prefilledGtin
                        )
                    }
                }
                dlg.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener {
                    val testo = input.text.toString().trim()
                    when {
                        testo.isEmpty() -> input.error = "Inserisci un articolo"
                        testo.contains(',') -> input.error = "Con una foto puoi aggiungere un articolo alla volta"
                        else -> {
                            dlg.dismiss()
                            mostraDialogSorgenteFotoNuovo(testo, destinazioneSelezionata())
                        }
                    }
                }
            }
            dlg.show()
        }
    }

    private fun mostraDialogSalvaModelloDaSezione(item: SpesaItem) {
        val input = EditText(this@MainActivity).apply {
            hint = "Nome modello"
            setPadding(48, 16, 48, 16)
        }
        AlertDialog.Builder(this@MainActivity)
            .setTitle("Salva modello")
            .setView(input)
            .setPositiveButton("Salva") { _, _ ->
                val nome = input.text.toString().trim()
                if (nome.isEmpty()) {
                    Toast.makeText(this@MainActivity, "Inserisci un nome modello", Toast.LENGTH_SHORT).show()
                    return@setPositiveButton
                }
                val itemsSezione = items.filter { current ->
                    val sameCategory = current.categoriaNome.equals(item.categoriaNome, ignoreCase = true)
                    val sameNoCategory = current.categoriaNome.isBlank() && item.categoriaNome.isBlank()
                    sameCategory || sameNoCategory
                }.map { it.nome }
                if (itemsSezione.isEmpty()) {
                    Toast.makeText(this@MainActivity, "Nessun item da salvare", Toast.LENGTH_SHORT).show()
                    return@setPositiveButton
                }
                AlertDialog.Builder(this@MainActivity)
                    .setTitle("Conferma modello")
                    .setMessage("Salvare il modello \"$nome\" con ${itemsSezione.size} articoli?\n\n${itemsSezione.joinToString("\n")}")
                    .setNegativeButton("Modifica nome", null)
                    .setPositiveButton("Conferma") { _, _ ->
                        lifecycleScope.launch {
                            val ok = withContext(Dispatchers.IO) {
                                runCatching {
                                    ApiClient.createModello(
                                        gruppoId = gruppoId,
                                        topicId = topicId,
                                        userId = userId,
                                        nome = nome,
                                        items = itemsSezione
                                    )
                                }.getOrDefault(false)
                            }
                            if (ok) {
                                mostraEsitoBreve("Modello salvato: $nome", true)
                            } else {
                                mostraEsitoBreve("Impossibile salvare il modello", false)
                            }
                        }
                    }
                    .show()
            }
            .setNegativeButton("Annulla", null)
            .show()
    }

    private fun productPreviewText(preview: ApiClient.ProductPreview): String {
        val format = NumberFormat.getNumberInstance(Locale.ITALY).apply { maximumFractionDigits = 1 }
        val details = buildList {
            preview.energyKcal100g?.let { add("${format.format(it)} kcal") }
            preview.sugars100g?.let { add("zuccheri ${format.format(it)} g") }
            preview.saturatedFat100g?.let { add("saturi ${format.format(it)} g") }
            preview.salt100g?.let { add("sale ${format.format(it)} g") }
        }
        val additives = preview.additives
            .map { it.uppercase(Locale.ROOT) }
            .take(8)
            .joinToString(" · ")
        val allergens = preview.allergens
            .map(::allergenLabel)
            .take(8)
            .joinToString(", ")
        val ingredients = preview.ingredientsText
            .replace(Regex("\\s+"), " ")
            .trim()
            .let { if (it.length > 220) "${it.take(217)}..." else it }
        return buildString {
            append("Open Food Facts")
            if (preview.nutriscoreGrade.isNotBlank()) {
                append(" · Nutri-Score ")
                append(preview.nutriscoreGrade.uppercase())
            }
            if (details.isNotEmpty()) {
                append("\nPer 100 g: ")
                append(details.joinToString(" · "))
            }
            preview.novaGroup?.takeIf { it in 1..4 }?.let {
                append("\nGruppo NOVA ")
                append(it)
                if (it == 4) append(" · alimento ultraprocessato")
            }
            if (additives.isNotEmpty()) {
                append("\nAdditivi dichiarati: ")
                append(additives)
                if (preview.additives.size > 8) append(" · +${preview.additives.size - 8}")
            }
            if (allergens.isNotEmpty()) {
                append("\nAllergeni dichiarati: ")
                append(allergens)
            }
            if (ingredients.isNotEmpty()) {
                append("\nIngredienti: ")
                append(ingredients)
            }
            preview.completeness?.takeIf { it in 0.0..1.0 }?.let {
                append("\nCompletezza scheda: ")
                append(NumberFormat.getPercentInstance(Locale.ITALY).format(it))
            }
        }
    }

    private fun allergenLabel(tag: String): String {
        return when (tag.lowercase(Locale.ROOT)) {
            "gluten" -> "glutine"
            "crustaceans" -> "crostacei"
            "eggs" -> "uova"
            "fish" -> "pesce"
            "peanuts" -> "arachidi"
            "soybeans" -> "soia"
            "milk" -> "latte"
            "nuts" -> "frutta a guscio"
            "celery" -> "sedano"
            "mustard" -> "senape"
            "sesame-seeds" -> "sesamo"
            "sulphur-dioxide-and-sulphites" -> "anidride solforosa e solfiti"
            "lupin" -> "lupini"
            "molluscs" -> "molluschi"
            else -> tag.replace('-', ' ')
        }
    }

    private fun opzioniCategoria(categorie: List<ApiClient.CategoriaItem>): List<CategoriaOption> {
        val categorieOrdinate = categorie
            .sortedWith(compareBy<ApiClient.CategoriaItem> { it.nome.lowercase(Locale.ROOT) }.thenBy { it.nome })

        return buildList {
            add(CategoriaOption(null, "", false, getString(R.string.nessuna_categoria)))
            addAll(categorieOrdinate.map { categoria ->
                val displayName = if (categoria.effimera) categoria.nome.lowercase(Locale.ROOT) else categoria.nome
                val marker = if (categoria.effimera) "◌ " else ""
                CategoriaOption(
                    id = categoria.id.takeIf { !categoria.effimera && it > 0 },
                    nome = categoria.nome,
                    effimera = categoria.effimera,
                    label = marker + LocalizationManager.localizedCategoryName(this@MainActivity, displayName)
                )
            })
        }
    }

    private fun nomeConCategoriaEffimera(nome: String, categoriaNome: String): String {
        val nomePulito = nome.trim()
        val categoriaPulita = categoriaNome.trim()
        if (nomePulito.isEmpty() || categoriaPulita.isEmpty() || nomePulito.contains("&")) return nomePulito
        return "$nomePulito & $categoriaPulita"
    }

    private fun aggiungiItem(testo: String, destinazione: AddDestination, linkUrl: String? = null, categoriaId: Int? = null, gtin: String? = null) {
        val usaSplit = linkUrl.isNullOrBlank() && gtin.isNullOrBlank()
        val payloadNome = if (linkUrl.isNullOrBlank()) {
            testo
        } else {
            "${testo.trim()} $LINK_MARKER ${linkUrl.trim()}"
        }
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    ApiClient.addItem(
                        destinazione.gruppoId,
                        destinazione.topicId,
                        payloadNome,
                        userId,
                        linkUrl = linkUrl,
                        gtin = gtin,
                        splitItems = usaSplit,
                        categoriaId = categoriaId
                    )
                        .also { if (it.isEmpty()) throw IllegalStateException("Articolo non creato") }
                }
            }
            result.onSuccess {
                aggiornaLista()
                mostraEsitoBreve("Aggiunto in ${destinazione.label}", true)
            }.onFailure {
                mostraEsitoBreve(it.message ?: "Errore aggiunta", false)
            }
        }
    }

    private fun toggleFavorite(item: SpesaItem) {
        val added = favoritesStore.toggle(item)
        adapter.notifyItemChanged(items.indexOf(item))
        mostraEsitoBreve(if (added) "Aggiunto ai preferiti" else "Rimosso dai preferiti", true)
    }

    private fun aggiungiItemConFoto(testo: String, uri: Uri, targetGruppoId: Int, targetTopicId: Int) {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                        ?: throw Exception("Impossibile leggere l'immagine")
                    val itemId = ApiClient.addItem(targetGruppoId, targetTopicId, testo, userId).firstOrNull()
                        ?: throw Exception("Articolo non creato")
                    if (!ApiClient.uploadFoto(itemId, userId, bytes)) {
                        throw Exception("Foto non caricata")
                    }
                }
            }
            result.onSuccess {
                aggiornaLista()
                mostraEsitoBreve("Aggiunto con foto", true)
            }.onFailure {
                mostraEsitoBreve(it.message ?: "Errore aggiunta foto", false)
            }
        }
    }

    private fun caricaInfoGruppo() {
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    val gId    = gruppoId
                    val tId    = topicId
                    val gruppi = ApiClient.getGruppiTyped(userId)
                    val topics = ApiClient.getTopics(gId)
                    val gNome  = if (gId == 0) "Lista Personale"
                                 else gruppi.find { it.id == gId }?.nome ?: "Lista"
                    val tNome  = if (gId == 0) ""
                                 else topics.find { it.topicId == tId }?.nome ?: "Principale"
                    GroupToolbarInfo(
                        esterni = gruppi.filter { it.nome.endsWith(SEGNO_ESTERNO) }.map { it.id }.toSet(),
                        nomeGruppo = gNome,
                        nomeTopic = tNome,
                        gruppoId = gId,
                        notifichePerGruppo = gruppi.mapNotNull { gruppo ->
                            gruppo.notificheOperazioni?.let { gruppo.id to it }
                        }.toMap()
                    )
                }
            }
            result.onSuccess { info ->
                val gNome = info.nomeGruppo
                val tNome = info.nomeTopic
                val gId = info.gruppoId
                gruppiEsterni.clear()
                gruppiEsterni.addAll(info.esterni)
                notificheOperazioniPerGruppo.clear()
                notificheOperazioniPerGruppo.putAll(info.notifichePerGruppo)
                adapter.notifyDataSetChanged()
                when (vistaAttuale) {
                    "oggi" -> {
                        tvGruppo.text = getString(R.string.vista_oggi)
                        tvTopic.visibility = android.view.View.GONE
                        ivToolbarNotification.visibility = android.view.View.GONE
                        applicaColoreToolbar(0, "")
                    }
                    "tutti" -> {
                        tvGruppo.text = getString(R.string.vista_tutti)
                        tvTopic.visibility = android.view.View.GONE
                        ivToolbarNotification.visibility = android.view.View.GONE
                        applicaColoreToolbar(0, "")
                    }
                    "miei" -> {
                        tvGruppo.text = getString(R.string.vista_miei)
                        tvTopic.visibility = android.view.View.GONE
                        ivToolbarNotification.visibility = android.view.View.GONE
                        applicaColoreToolbar(0, "")
                    }
                    else -> {
                        tvGruppo.text = "$gNome \u25BE"
                        tvTopic.text  = if (tNome.isEmpty()) "" else "$tNome \u25BE"
                        tvTopic.visibility = if (tNome.isEmpty()) android.view.View.GONE else android.view.View.VISIBLE
                        aggiornaStatoNotificheToolbar(gId, info.notifichePerGruppo[gId])
                        applicaColoreToolbar(gId, tNome)
                    }
                }
                evidenziaVoceDrawer()
                // aggiorna sottotitolo header drawer
                val header = findViewById<com.google.android.material.navigation.NavigationView>(R.id.navView).getHeaderView(0)
                header.findViewById<TextView>(R.id.tvGruppoNome).text =
                    if (gId == 0) "🔒 Lista Personale" else "$gNome${if (tNome.isNotEmpty()) " • $tNome" else ""}"
            }
        }
    }

    private data class GroupToolbarInfo(
        val esterni: Set<Int>,
        val nomeGruppo: String,
        val nomeTopic: String,
        val gruppoId: Int,
        val notifichePerGruppo: Map<Int, Boolean>
    )

    private fun aggiornaStatoNotificheToolbar(gruppoId: Int, notificheOperazioni: Boolean?) {
        if (gruppoId == 0 || notificheOperazioni == null) {
            ivToolbarNotification.visibility = android.view.View.GONE
            return
        }

        val attive = notificheOperazioni
        ivToolbarNotification.setImageResource(if (attive) R.drawable.ic_volume_up else R.drawable.ic_volume_off)
        ivToolbarNotification.contentDescription = getString(
            if (attive) R.string.notifiche_operative_attive else R.string.notifiche_operative_disattivate
        )
        ivToolbarNotification.tooltipText = ivToolbarNotification.contentDescription
        ivToolbarNotification.visibility = android.view.View.VISIBLE
    }

    private fun mostraDialogCambioTopic() = mostraDialogSceltaDestinazione()

    private fun mostraDialogCambioGruppo() = mostraDialogSceltaDestinazione()

    private fun mostraDialogSceltaDestinazione() {
        lifecycleScope.launch {
            val destinazioni = withContext(Dispatchers.IO) {
                runCatching {
                    val gruppi = ApiClient.getGruppiTyped(userId)
                    buildList {
                        add(AddDestination(0, 0, "Lista Personale"))
                        gruppi.filter { it.id != 0 }.forEach { gruppo ->
                            val topics = ApiClient.getTopics(gruppo.id)
                            if (topics.isEmpty()) {
                                add(AddDestination(gruppo.id, 0, "${gruppo.nome}: Principale"))
                            } else {
                                topics.forEach { topic ->
                                    add(AddDestination(gruppo.id, topic.topicId, "${gruppo.nome}: ${topic.nome}"))
                                }
                            }
                        }
                    }
                }.getOrDefault(emptyList())
            }
            if (destinazioni.isEmpty()) {
                Toast.makeText(this@MainActivity, "Nessuna destinazione disponibile", Toast.LENGTH_SHORT).show()
                return@launch
            }

            val radioGroup = android.widget.RadioGroup(this@MainActivity).apply {
                orientation = android.widget.RadioGroup.VERTICAL
            }
            val currentIndex = destinazioni.indexOfFirst {
                it.gruppoId == gruppoId && it.topicId == topicId
            }.takeIf { it >= 0 } ?: 0

            destinazioni.forEachIndexed { index, destinazione ->
                radioGroup.addView(android.widget.RadioButton(this@MainActivity).apply {
                    id = android.view.View.generateViewId()
                    text = destinazione.label
                    tag = index
                    isChecked = index == currentIndex
                })
            }

            val dp = resources.displayMetrics.density
            val content = android.widget.LinearLayout(this@MainActivity).apply {
                orientation = android.widget.LinearLayout.VERTICAL
                setPadding((24 * dp).toInt(), 0, (24 * dp).toInt(), 0)
                addView(android.widget.ScrollView(this@MainActivity).apply {
                    addView(radioGroup)
                }, android.widget.LinearLayout.LayoutParams(
                    android.widget.LinearLayout.LayoutParams.MATCH_PARENT,
                    (320 * dp).toInt()
                ))
            }

            val dialog = android.app.AlertDialog.Builder(this@MainActivity)
                .setTitle("Seleziona destinazione")
                .setView(content)
                .setPositiveButton("OK", null)
                .setNegativeButton("Annulla", null)
                .create()

            dialog.setOnShowListener {
                dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                    val selectedRadio = radioGroup.findViewById<android.widget.RadioButton>(radioGroup.checkedRadioButtonId)
                    val selected = if (selectedRadio != null) {
                        destinazioni[selectedRadio.tag as Int]
                    } else {
                        destinazioni[currentIndex]
                    }

                    prefs().edit()
                        .putInt("gruppo_id", selected.gruppoId)
                        .putInt("topic_id", selected.topicId)
                        .apply()
                    vistaAttuale = ""
                    aggiornaLista()
                    caricaInfoGruppo()
                    invalidateOptionsMenu()
                    dialog.dismiss()
                }
            }
            dialog.show()
        }
    }

    @Volatile private var migrando = false

    private fun avvioIniziale(prefs: android.content.SharedPreferences) {
        if (prefs.contains("api_url")) {
            aggiornaStrutturaDrawer()
            aggiornaLista()
            caricaInfoGruppo()
            if (prefs.getInt("user_id", 0) == 0) {
                mostraDialogCollegaTelegram(primoAvvio = true)
            } else {
                tryConsumePendingShare()
            }
        } else {
            mostraDialogPrimoCollegamento()
        }
    }

    /**
     * Prima installazione: indirizzo del server (già compilato) e PIN, senza token.
     * Il PIN stesso verifica che il server risponda, perché /ping senza token non passa.
     */
    private fun mostraDialogPrimoCollegamento() {
        val dp = resources.displayMetrics.density
        val layout = android.widget.LinearLayout(this).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            setPadding((24 * dp).toInt(), (16 * dp).toInt(), (24 * dp).toInt(), 8)
        }
        android.widget.TextView(this).apply {
            text = "Per collegare l'app serve un PIN a 6 cifre: chiedilo a chi gestisce il gruppo (vale 60 minuti, una volta sola). Se usi Telegram, scrivi al bot /collegaapp."
            setPadding(0, 0, 0, (12 * dp).toInt())
        }.also { layout.addView(it) }
        val etUrl = EditText(this).apply {
            hint = "Indirizzo del server"
            setText("https://bennyspesapub.duckdns.org:4443")
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_VARIATION_URI
        }
        val etPin = EditText(this).apply {
            hint = "PIN a 6 cifre"
            inputType = android.text.InputType.TYPE_CLASS_NUMBER
            maxLines = 1
        }
        layout.addView(etUrl)
        layout.addView(etPin)
        val dlg = AlertDialog.Builder(this)
            .setTitle("Collega l'app")
            .setView(layout)
            .setCancelable(false)
            .setPositiveButton("Collega", null)
            .setNeutralButton("Impostazioni avanzate", null)
            .create()
        dlg.setOnShowListener {
            dlg.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener {
                dlg.dismiss()
                mostraDialogConfigRete(primoAvvio = true)
            }
            dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val url = etUrl.text.toString().trim().trimEnd('/')
                val pin = etPin.text.toString().trim()
                if (!url.startsWith("http://") && !url.startsWith("https://")) {
                    etUrl.error = getString(R.string.inserisci_url_completo)
                    return@setOnClickListener
                }
                if (pin.length != 6) {
                    etPin.error = "Inserisci 6 cifre"
                    return@setOnClickListener
                }
                dlg.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = false
                lifecycleScope.launch {
                    val result = withContext(Dispatchers.IO) {
                        runCatching {
                            ApiClient.configure(url = url, tok = "")
                            ApiClient.collegaPin(pin)
                        }
                    }
                    dlg.getButton(AlertDialog.BUTTON_POSITIVE).isEnabled = true
                    val r = result.getOrNull()
                    if (r != null) {
                        prefs().edit()
                            .putString("api_url", url)
                            .putString("api_token", r.token ?: "")
                            .putInt("user_id", r.userId)
                            .putString("user_first_name", r.firstName)
                            .apply()
                        ApiClient.configure(url = url, tok = r.token ?: "")
                        dlg.dismiss()
                        aggiornaNomeUtente()
                        aggiornaStrutturaDrawer()
                        aggiornaLista()
                        caricaInfoGruppo()
                        Toast.makeText(this@MainActivity, "\u2713 Benvenuto, ${r.firstName}!", Toast.LENGTH_LONG).show()
                        tryConsumePendingShare()
                    } else {
                        val msg = result.exceptionOrNull()?.message.orEmpty()
                        etPin.error = when {
                            msg.contains("HTTP 404") -> getString(R.string.pin_non_valido)
                            msg.contains("HTTP 429") -> "Troppi tentativi: riprova tra qualche minuto"
                            else -> getString(R.string.server_non_raggiungibile)
                        }
                    }
                }
            }
        }
        dlg.show()
    }

    private fun prefs() = getSharedPreferences("botspesa_prefs", Context.MODE_PRIVATE)
}
